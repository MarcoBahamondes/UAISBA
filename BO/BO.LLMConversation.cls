/// Business Operation: Conversacion LLM con RAG
/// Gestiona el cuestionario conversacional con el paciente usando un LLM
/// alimentado con RAG (Retrieval-Augmented Generation) desde la base de
/// conocimiento vectorial de protocolos ESI.
Class Triage.BO.LLMConversation Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// URL del endpoint LLM (API compatible con OpenAI)
Property LLMEndpoint As %String [ InitialExpression = "http://llm-service.local:8080/v1/chat/completions" ];

/// Modelo LLM a utilizar
Property LLMModel As %String [ InitialExpression = "gpt-4o-mini" ];

/// Maximo de turnos de conversacion
Property MaxTurns As %Integer [ InitialExpression = 8 ];

/// Numero de chunks RAG a incluir en contexto
Property RAGTopK As %Integer [ InitialExpression = 5 ];

/// Temperature del LLM
Property Temperature As %Numeric [ InitialExpression = 0.3 ];

Parameter SETTINGS = "LLMEndpoint:Basic,LLMModel:Basic,MaxTurns:Basic,RAGTopK:Basic,Temperature:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.LLMRequest">
        <Method>ConductConversation</Method>
    </MapItem>
</MapItems>
}

/// Conduce la conversacion de triage con el paciente
Method ConductConversation(pRequest As Triage.Msg.LLMRequest, Output pResponse As Triage.Msg.LLMResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.LLMResponse).%New()

    Try {
        // Paso 1: Buscar protocolos relevantes en la base vectorial (RAG)
        Set tRAGContext = ..RetrieveRAGContext(pRequest)

        // Paso 2: Construir system prompt con contexto
        Set tSystemPrompt = ..BuildSystemPrompt(pRequest, tRAGContext)

        // Paso 3: Inicializar historial de conversacion
        Set tMessages = ##class(%DynamicArray).%New()
        Do tMessages.%Push({"role": "system", "content": (tSystemPrompt)})

        // Paso 4: Loop de conversacion
        Set tTurn = 0
        Set tComplete = 0

        While ('tComplete && (tTurn < ..MaxTurns)) {
            Set tTurn = tTurn + 1

            // Generar siguiente pregunta/respuesta del asistente
            Set tStartTime = $ZHorolog
            Set tAssistantMsg = ..CallLLM(tMessages)
            Set tLatency = ($ZHorolog - tStartTime) * 1000

            If (tAssistantMsg = "") {
                $$$LOGWARNING("LLM no retorno respuesta en turno " _ tTurn)
                Quit
            }

            // Fiscalizar la respuesta antes de entregarla al paciente
            Set tSC = ..FiscalizeResponse(pRequest.SessionUUID, tAssistantMsg, .tFiscalResult)
            If (tFiscalResult.FinalAction = "BLOCK") {
                // Regenerar con instruccion de correccion
                Do tMessages.%Push({"role": "system", "content": ("INSTRUCCION: Tu respuesta anterior fue bloqueada por: " _ tFiscalResult.BlockReason _ ". Regenera sin ese problema.")})
                Continue
            }
            Set tDeliveredMsg = tFiscalResult.DeliveredText

            // Registrar turno del asistente
            Do tMessages.%Push({"role": "assistant", "content": (tDeliveredMsg)})
            Do ..LogConversationTurn(pRequest.SessionUUID, tTurn, "ASSISTANT", tDeliveredMsg, tLatency)

            // Verificar si el cuestionario esta completo
            If ..IsConversationComplete(tDeliveredMsg) {
                Set tComplete = 1
                Quit
            }

            // Simular respuesta del paciente (en produccion viene del kiosco)
            // En el flujo real, aqui se espera input del paciente via el kiosco
            Set tPatientInput = ..WaitForPatientInput(pRequest.SessionUUID, tTurn)
            If (tPatientInput = "") {
                $$$LOGWARNING("Timeout esperando respuesta del paciente en turno " _ tTurn)
                Quit
            }

            Do tMessages.%Push({"role": "user", "content": (tPatientInput)})
            Do ..LogConversationTurn(pRequest.SessionUUID, tTurn, "PATIENT", tPatientInput, 0)
        }

        // Paso 5: Extraer sintomas estructurados de la conversacion
        Set pResponse.StructuredSymptoms = ..ExtractStructuredSymptoms(tMessages)
        Set pResponse.TotalTurns = tTurn
        Set pResponse.ConversationComplete = tComplete

        $$$LOGINFO("Conversacion completada en " _ tTurn _ " turnos. Completa: " _ tComplete)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en LLM Conversation: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Busca protocolos relevantes en IRIS Vector Search (RAG)
Method RetrieveRAGContext(pRequest As Triage.Msg.LLMRequest) As %String
{
    Set tContext = ""
    Try {
        // Construir query semantica basada en contexto del paciente
        Set tQuery = "triage urgencia"
        If $IsObject(pRequest.VitalSigns) {
            If (pRequest.VitalSigns.PainLevel > 7) { Set tQuery = tQuery _ " dolor severo" }
            If (pRequest.VitalSigns.SpO2 < 92) { Set tQuery = tQuery _ " hipoxia dificultad respiratoria" }
            If (pRequest.VitalSigns.Temperature > 38.5) { Set tQuery = tQuery _ " fiebre alta" }
        }

        // Generar embedding de la query
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tQueryVector = tPython.GenerateTextEmbedding(tQuery)

        // Busqueda KNN en IRIS
        Set tSQL = "SELECT TOP ? ChunkText, VECTOR_COSINE(Embedding, ?) AS Score, DocID "
                 _ "FROM Vector.KnowledgeChunk "
                 _ "WHERE Metadata_Status = 'ACTIVE' "
                 _ "AND VECTOR_COSINE(Embedding, ?) > 0.60 "
                 _ "ORDER BY Score DESC"

        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, ..RAGTopK, tQueryVector, tQueryVector)

        Set tChunkIDs = ""
        While tRS.%Next() {
            Set tContext = tContext _ $Char(10) _ "---" _ $Char(10) _ tRS.%Get("ChunkText")
            Set tChunkIDs = tChunkIDs _ $Select(tChunkIDs '= "": ",", 1:"") _ tRS.%Get("DocID")
        }

        // Registrar busqueda en log
        Set tSQL = "INSERT INTO Vector.SearchLog (SessionUUID, QueryText, K, TopScore, ResultCount) "
                 _ "VALUES (?, ?, ?, ?, ?)"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.SessionUUID, tQuery, ..RAGTopK, "", "")

    } Catch ex {
        $$$LOGWARNING("Error en RAG retrieval: " _ ex.DisplayString())
    }
    Quit tContext
}

/// Construye el system prompt con contexto del paciente y protocolos RAG
Method BuildSystemPrompt(pRequest As Triage.Msg.LLMRequest, pRAGContext As %String) As %String
{
    Set tPrompt = "Eres una enfermera de triage experimentada en un servicio de urgencias. "
                _ "Tu objetivo es conducir un cuestionario breve para evaluar la urgencia del paciente "
                _ "segun el indice ESI (Emergency Severity Index, niveles 1-5). "
                _ $Char(10,10)
                _ "REGLAS ESTRICTAS:" _ $Char(10)
                _ "- Haz preguntas claras y breves en espanol." _ $Char(10)
                _ "- NO diagnostiques ni recetes." _ $Char(10)
                _ "- NO uses jerga medica sin explicar." _ $Char(10)
                _ "- Cuando tengas suficiente informacion, indica [CUESTIONARIO_COMPLETO] y resume los sintomas." _ $Char(10)
                _ "- Maximo 6 preguntas. Se conciso." _ $Char(10)
                _ "- Siempre transmite calma." _ $Char(10,10)

    // Agregar contexto del paciente
    If $IsObject(pRequest.PatientContext) {
        Set tPrompt = tPrompt _ "CONTEXTO DEL PACIENTE:" _ $Char(10)
        Set tPrompt = tPrompt _ "- Edad: " _ ..CalculateAge(pRequest.PatientContext.DateOfBirth) _ " anios" _ $Char(10)
        Set tPrompt = tPrompt _ "- Genero: " _ pRequest.PatientContext.Gender _ $Char(10)
        If (pRequest.PatientContext.Allergies '= "") {
            Set tPrompt = tPrompt _ "- Alergias: " _ pRequest.PatientContext.Allergies _ $Char(10)
        }
        Set tPrompt = tPrompt _ $Char(10)
    }

    // Agregar signos vitales
    If $IsObject(pRequest.VitalSigns) {
        Set tPrompt = tPrompt _ "SIGNOS VITALES CAPTURADOS:" _ $Char(10)
        Set tPrompt = tPrompt _ "- FC: " _ pRequest.VitalSigns.HeartRate _ " bpm" _ $Char(10)
        Set tPrompt = tPrompt _ "- PA: " _ pRequest.VitalSigns.SystolicBP _ "/" _ pRequest.VitalSigns.DiastolicBP _ " mmHg" _ $Char(10)
        Set tPrompt = tPrompt _ "- SpO2: " _ pRequest.VitalSigns.SpO2 _ "%" _ $Char(10)
        Set tPrompt = tPrompt _ "- Temp: " _ pRequest.VitalSigns.Temperature _ " C" _ $Char(10)
        Set tPrompt = tPrompt _ $Char(10)
    }

    // Agregar contexto RAG
    If (pRAGContext '= "") {
        Set tPrompt = tPrompt _ "PROTOCOLOS ESI RELEVANTES (usa como referencia):" _ $Char(10)
        Set tPrompt = tPrompt _ pRAGContext _ $Char(10,10)
    }

    Set tPrompt = tPrompt _ "Comienza saludando al paciente y preguntando el motivo de su visita."

    Quit tPrompt
}

/// Llama al LLM y retorna la respuesta
Method CallLLM(pMessages As %DynamicArray) As %String
{
    Set tResponse = ""
    Try {
        Set tBody = {}
        Set tBody.model = ..LLMModel
        Set tBody.messages = pMessages
        Set tBody.temperature = ..Temperature
        Set tBody.max_tokens = 300

        Set tHTTP = ##class(%Net.HttpRequest).%New()
        Set tHTTP.Server = $Piece(..LLMEndpoint, "://", 2)
        Set tHTTP.ContentType = "application/json"
        Do tHTTP.EntityBody.Write(tBody.%ToJSON())

        Set tSC = tHTTP.Post(..LLMEndpoint)
        If $$$ISOK(tSC) {
            Set tResult = ##class(%DynamicObject).%FromJSON(tHTTP.HttpResponse.Data)
            Set tResponse = tResult.choices.%Get(0).message.content
        }
    } Catch ex {
        $$$LOGERROR("Error llamando LLM: " _ ex.DisplayString())
    }
    Quit tResponse
}

/// Fiscaliza una respuesta del LLM via el Business Process Fiscal
Method FiscalizeResponse(pSessionUUID As %String, pText As %String, Output pResult As Triage.Msg.FiscalResponse) As %Status
{
    Set tRequest = ##class(Triage.Msg.FiscalRequest).%New()
    Set tRequest.SessionUUID = pSessionUUID
    Set tRequest.ResponseText = pText
    Quit ..SendRequestSync("Triage.BP.FiscalProcess", tRequest, .pResult, 5)
}

/// Verifica si la conversacion esta completa
Method IsConversationComplete(pText As %String) As %Boolean
{
    Quit (pText [ "[CUESTIONARIO_COMPLETO]")
}

/// Espera la respuesta del paciente desde el kiosco
Method WaitForPatientInput(pSessionUUID As %String, pTurn As %Integer) As %String
{
    // En produccion: lee del buffer del kiosco via message queue
    // Timeout: 60 segundos
    Quit ""  // Placeholder - el input real viene del kiosco
}

/// Extrae sintomas estructurados de la conversacion completa
Method ExtractStructuredSymptoms(pMessages As %DynamicArray) As Triage.Msg.StructuredSymptoms
{
    Set tSymptoms = ##class(Triage.Msg.StructuredSymptoms).%New()
    Try {
        // Agregar instruccion de extraccion
        Set tExtractMessages = pMessages.%ConstructClone()
        Do tExtractMessages.%Push({
            "role": "system",
            "content": "Resume los sintomas del paciente en formato JSON: {chiefComplaint, symptoms:[], painLevel, duration, onset, aggravating, alleviating}"
        })
        Set tJSON = ..CallLLM(tExtractMessages)
        If (tJSON '= "") {
            Set tObj = ##class(%DynamicObject).%FromJSON(tJSON)
            Set tSymptoms.ChiefComplaint = tObj.chiefComplaint
            Set tSymptoms.SymptomsJSON = tJSON
        }
    } Catch ex {
        $$$LOGWARNING("Error extrayendo sintomas: " _ ex.DisplayString())
    }
    Quit tSymptoms
}

/// Registra un turno de conversacion en la base de datos
Method LogConversationTurn(pSessionUUID As %String, pTurn As %Integer, pRole As %String, pMessage As %String, pLatency As %Integer)
{
    Set tSQL = "INSERT INTO Triage.ConversationLog "
             _ "(SessionUUID, TurnIndex, Role, Message, LatencyMs, ModelUsed) "
             _ "VALUES (?, ?, ?, ?, ?, ?)"
    Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
        pSessionUUID, pTurn, pRole, pMessage, pLatency, ..LLMModel)
}

/// Calcula edad
Method CalculateAge(pDOB As %String) As %Integer
{
    Try { Quit ($Horolog - $ZDateH(pDOB, 3)) \ 365 }
    Catch { Quit 0 }
}

}
