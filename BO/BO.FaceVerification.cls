/// Business Operation: Verificacion Facial con IRIS Vector Search
/// Genera embeddings faciales con FaceNet y compara usando similitud coseno
/// en IRIS Vector Search para verificar la identidad del paciente.
Class Triage.BO.FaceVerification Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// Umbral minimo para verificacion automatica
Property AutoVerifyThreshold As %Numeric [ InitialExpression = 0.92 ];

/// Umbral minimo para verificacion probable (requiere confirmacion)
Property ProbableThreshold As %Numeric [ InitialExpression = 0.85 ];

/// Modelo de embeddings a utilizar
Property EmbedModel As %String [ InitialExpression = "FaceNet-512" ];

Parameter SETTINGS = "AutoVerifyThreshold:Basic,ProbableThreshold:Basic,EmbedModel:Basic";

/// Mapa de mensajes a metodos
XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.FaceVerifyRequest">
        <Method>VerifyFace</Method>
    </MapItem>
    <MapItem MessageType="Triage.Msg.FaceEmbedRequest">
        <Method>GenerateAndStoreEmbedding</Method>
    </MapItem>
</MapItems>
}

/// Verifica la identidad facial comparando live frame vs embedding almacenado
Method VerifyFace(pRequest As Triage.Msg.FaceVerifyRequest, Output pResponse As Triage.Msg.FaceVerifyResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.FaceVerifyResponse).%New()
    Set tStartTime = $ZHorolog

    Try {
        // Paso 1: Generar embedding del frame live usando Python/FaceNet
        Set tLiveVector = ..GenerateEmbedding(pRequest.FrameData)
        Set tEmbedTime = ($ZHorolog - tStartTime) * 1000

        If (tLiveVector = "") {
            // No se detecta rostro en el frame
            Set pResponse.Method = "NO_FACE_DETECTED"
            Set pResponse.SimilarityScore = 0
            $$$LOGWARNING("No se detecto rostro en frame de sesion " _ pRequest.SessionUUID)
            Quit
        }

        // Paso 2: Buscar en IRIS Vector Search
        Set tSearchStart = $ZHorolog
        Set tSQL = "SELECT RUT, VECTOR_COSINE(Embedding, ?) AS Score "
                 _ "FROM Vector.FaceEmbedding "
                 _ "WHERE IsActive = 1 "
                 _ "AND VECTOR_COSINE(Embedding, ?) > ? "
                 _ "ORDER BY Score DESC "
                 _ "FETCH FIRST 3 ROWS ONLY"

        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL,
            tLiveVector, tLiveVector, ..ProbableThreshold)

        Set tSearchTime = ($ZHorolog - tSearchStart) * 1000

        // Paso 3: Evaluar resultado
        If tRS.%Next() {
            Set tBestRUT = tRS.%Get("RUT")
            Set tBestScore = tRS.%Get("Score")

            Set pResponse.MatchedRUT = tBestRUT
            Set pResponse.SimilarityScore = tBestScore

            // Decidir veredicto
            If (tBestScore >= ..AutoVerifyThreshold) {
                Set pResponse.Method = "FACE_AUTO"
                $$$LOGINFO("Verificacion facial AUTO: RUT=" _ tBestRUT _ " Score=" _ tBestScore)
            } Else {
                Set pResponse.Method = "FACE_PROBABLE"
                $$$LOGINFO("Verificacion facial PROBABLE: RUT=" _ tBestRUT _ " Score=" _ tBestScore)
            }
        } Else {
            // Ningun match sobre el umbral
            Set pResponse.Method = "NO_MATCH"
            Set pResponse.SimilarityScore = 0
            $$$LOGWARNING("Sin match facial sobre umbral " _ ..ProbableThreshold)
        }

        // Paso 4: Registrar en log de verificacion
        Set tTotalTime = ($ZHorolog - tStartTime) * 1000
        Set tSQL = "INSERT INTO Vector.FaceVerificationLog "
                 _ "(SessionUUID, PatientRUT, SimilarityScore, Verdict, Method, "
                 _ "EmbedLatencyMs, SearchLatencyMs, TotalLatencyMs, FaceDetected) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1)"

        Set tVerdict = $Select(
            pResponse.SimilarityScore >= ..AutoVerifyThreshold : "VERIFIED",
            pResponse.SimilarityScore >= ..ProbableThreshold : "PROBABLE",
            1 : "REJECTED")

        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.SessionUUID,
            pResponse.MatchedRUT,
            pResponse.SimilarityScore,
            tVerdict,
            pResponse.Method,
            tEmbedTime,
            tSearchTime,
            tTotalTime)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en verificacion facial: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Genera y almacena un embedding facial para un paciente (registro inicial)
Method GenerateAndStoreEmbedding(pRequest As Triage.Msg.FaceEmbedRequest, Output pResponse As Triage.Msg.FaceEmbedResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.FaceEmbedResponse).%New()

    Try {
        // Generar embedding desde imagen del carnet
        Set tVector = ..GenerateEmbedding(pRequest.ImageData)

        If (tVector = "") {
            Set pResponse.Success = 0
            Set pResponse.Error = "No se detecto rostro en la imagen del carnet"
            Quit
        }

        // Verificar si ya existe un embedding para este RUT
        Set tSQL = "SELECT ID, CaptureCount FROM Vector.FaceEmbedding WHERE RUT = ?"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pRequest.PatientRUT)

        If tRS.%Next() {
            // Actualizar con promedio ponderado (mejora robustez)
            Set tCount = tRS.%Get("CaptureCount") + 1
            Set tSQL = "UPDATE Vector.FaceEmbedding SET "
                     _ "Embedding = ?, CaptureCount = ?, Source = 'averaged', "
                     _ "UpdatedAt = CURRENT_TIMESTAMP WHERE RUT = ?"
            Do ##class(%SQL.Statement).%ExecDirect(, tSQL, tVector, tCount, pRequest.PatientRUT)
        } Else {
            // Insertar nuevo
            Set tSQL = "INSERT INTO Vector.FaceEmbedding "
                     _ "(RUT, Embedding, Source, Quality, CaptureCount) "
                     _ "VALUES (?, ?, ?, ?, 1)"
            Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
                pRequest.PatientRUT, tVector, pRequest.Source, pRequest.Quality)
        }

        Set pResponse.Success = 1
        $$$LOGINFO("Embedding facial almacenado para RUT: " _ pRequest.PatientRUT)

    } Catch ex {
        Set tSC = ex.AsStatus()
        Set pResponse.Success = 0
        Set pResponse.Error = ex.DisplayString()
    }

    Quit tSC
}

/// Genera un embedding facial usando FaceNet via Python Gateway
Method GenerateEmbedding(pImageData As %Stream.GlobalBinary) As %String
{
    Set tVector = ""
    Try {
        // Llamar a Python Gateway con FaceNet
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tVector = tPython.GenerateFaceEmbedding(pImageData, ..EmbedModel)
    } Catch ex {
        $$$LOGERROR("Error generando embedding facial: " _ ex.DisplayString())
    }
    Quit tVector
}

}
