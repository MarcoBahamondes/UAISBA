/// Business Operation: Base de Conocimiento Vectorial
/// Gestiona la busqueda semantica KNN en la base de conocimiento de
/// protocolos ESI, guias clinicas y casos de referencia.
/// Implementa retrieval con re-ranking opcional.
Class Triage.BO.KnowledgeBase Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// Modelo de embeddings para texto
Property EmbedModel As %String [ InitialExpression = "all-MiniLM-L6-v2" ];

/// Dimensiones del embedding
Property EmbedDimensions As %Integer [ InitialExpression = 384 ];

/// K por defecto para busqueda KNN
Property DefaultK As %Integer [ InitialExpression = 5 ];

/// Umbral minimo de similitud
Property MinScore As %Numeric [ InitialExpression = 0.60 ];

/// Activar re-ranking con cross-encoder
Property UseReranking As %Boolean [ InitialExpression = 1 ];

/// Spread minimo para activar re-ranking
Property RerankSpreadThreshold As %Numeric [ InitialExpression = 0.15 ];

Parameter SETTINGS = "EmbedModel:Basic,DefaultK:Basic,MinScore:Basic,UseReranking:Basic,RerankSpreadThreshold:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.KnowledgeSearchRequest">
        <Method>SemanticSearch</Method>
    </MapItem>
    <MapItem MessageType="Triage.Msg.KnowledgeIndexRequest">
        <Method>IndexDocument</Method>
    </MapItem>
</MapItems>
}

/// Ejecuta busqueda semantica KNN en la base de conocimiento
Method SemanticSearch(pRequest As Triage.Msg.KnowledgeSearchRequest, Output pResponse As Triage.Msg.KnowledgeSearchResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.KnowledgeSearchResponse).%New()
    Set tStartTime = $ZHorolog

    Try {
        // Paso 1: Generar embedding de la query
        Set tEmbedStart = $ZHorolog
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tQueryVector = tPython.GenerateTextEmbedding(pRequest.QueryText)
        Set tEmbedMs = ($ZHorolog - tEmbedStart) * 1000

        If (tQueryVector = "") {
            $$$LOGERROR("Error generando embedding para query: " _ pRequest.QueryText)
            Quit
        }

        // Paso 2: Construir query SQL con filtros
        Set tK = $Select(pRequest.K > 0 : pRequest.K, 1 : ..DefaultK)
        // Pedir mas candidatos si vamos a hacer re-ranking
        Set tFetchK = $Select(..UseReranking : tK * 2, 1 : tK)

        Set tSQL = "SELECT TOP ? "
                 _ "ID, DocID, ChunkIndex, ChunkText, "
                 _ "Metadata_Area, Metadata_Category, Metadata_Version, Metadata_EvidenceLevel, "
                 _ "VECTOR_COSINE(Embedding, ?) AS Score "
                 _ "FROM Vector.KnowledgeChunk "
                 _ "WHERE Metadata_Status = 'ACTIVE' "

        // Aplicar filtros opcionales de metadata
        Set tParams = ##class(%ListOfDataTypes).%New()
        Do tParams.Insert(tFetchK)
        Do tParams.Insert(tQueryVector)

        If (pRequest.FilterArea '= "") {
            Set tSQL = tSQL _ "AND Metadata_Area IN (" _ ..QuoteList(pRequest.FilterArea) _ ") "
        }
        If (pRequest.FilterCategory '= "") {
            Set tSQL = tSQL _ "AND Metadata_Category = '" _ pRequest.FilterCategory _ "' "
        }
        If (pRequest.FilterMinVersion '= "") {
            Set tSQL = tSQL _ "AND Metadata_Version >= '" _ pRequest.FilterMinVersion _ "' "
        }
        If (pRequest.FilterEvidenceLevel '= "") {
            Set tSQL = tSQL _ "AND Metadata_EvidenceLevel IN (" _ ..QuoteList(pRequest.FilterEvidenceLevel) _ ") "
        }

        Set tSQL = tSQL _ "AND VECTOR_COSINE(Embedding, ?) > ? "
                 _ "ORDER BY Score DESC"

        // Paso 3: Ejecutar busqueda KNN
        Set tSearchStart = $ZHorolog
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, tFetchK, tQueryVector, tQueryVector, ..MinScore)
        Set tSearchMs = ($ZHorolog - tSearchStart) * 1000

        // Recopilar resultados
        Set tResults = ##class(%DynamicArray).%New()
        Set tTopScore = 0
        Set tBottomScore = 1

        While tRS.%Next() {
            Set tItem = {}
            Set tItem.chunkId = tRS.%Get("DocID") _ "-C" _ tRS.%Get("ChunkIndex")
            Set tItem.text = tRS.%Get("ChunkText")
            Set tItem.score = tRS.%Get("Score")
            Set tItem.area = tRS.%Get("Metadata_Area")
            Set tItem.category = tRS.%Get("Metadata_Category")
            Set tItem.version = tRS.%Get("Metadata_Version")
            Set tItem.evidence = tRS.%Get("Metadata_EvidenceLevel")
            Do tResults.%Push(tItem)

            If (tItem.score > tTopScore) { Set tTopScore = tItem.score }
            Set tBottomScore = tItem.score
        }

        // Paso 4: Re-ranking opcional con cross-encoder
        Set tRerankMs = 0
        If (..UseReranking && (tResults.%Size() > tK)) {
            Set tSpread = tTopScore - tBottomScore
            If (tSpread < ..RerankSpreadThreshold) {
                Set tRerankStart = $ZHorolog
                Set tResults = ..CrossEncoderRerank(pRequest.QueryText, tResults, tK)
                Set tRerankMs = ($ZHorolog - tRerankStart) * 1000
                $$$LOGINFO("Re-ranking aplicado. Spread: " _ tSpread _ " < " _ ..RerankSpreadThreshold)
            } Else {
                // Sin re-ranking: truncar a K
                Set tTruncated = ##class(%DynamicArray).%New()
                For i = 0:1:(tK-1) {
                    If (i < tResults.%Size()) { Do tTruncated.%Push(tResults.%Get(i)) }
                }
                Set tResults = tTruncated
            }
        }

        // Paso 5: Preparar respuesta
        Set pResponse.Results = tResults
        Set pResponse.ResultCount = tResults.%Size()
        Set pResponse.TopScore = tTopScore

        // Paso 6: Registrar en SearchLog
        Set tTotalMs = ($ZHorolog - tStartTime) * 1000
        Set tSQL = "INSERT INTO Vector.SearchLog "
                 _ "(SessionUUID, QueryText, K, TopScore, BottomScore, ResultCount, "
                 _ "EmbedLatencyMs, SearchLatencyMs, RerankLatencyMs, TotalLatencyMs, UsedRerank) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.SessionUUID, pRequest.QueryText, tK,
            tTopScore, tBottomScore, pResponse.ResultCount,
            tEmbedMs, tSearchMs, tRerankMs, tTotalMs, (tRerankMs > 0))

        $$$LOGINFO("KNN Search: " _ pResponse.ResultCount _ " resultados en " _ tTotalMs _ "ms")

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en busqueda semantica: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Re-ranking con cross-encoder (ms-marco-MiniLM-L-6-v2)
Method CrossEncoderRerank(pQuery As %String, pCandidates As %DynamicArray, pK As %Integer) As %DynamicArray
{
    Set tReranked = pCandidates  // Fallback: devolver sin re-rank
    Try {
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()

        // Preparar pares (query, document) para el cross-encoder
        Set tPairs = ##class(%DynamicArray).%New()
        For i = 0:1:(pCandidates.%Size()-1) {
            Set tPair = {}
            Set tPair.query = pQuery
            Set tPair.document = pCandidates.%Get(i).text
            Set tPair.originalIndex = i
            Do tPairs.%Push(tPair)
        }

        // Ejecutar cross-encoder via Python
        Set tScores = tPython.CrossEncoderRerank(tPairs.%ToJSON())
        Set tScoresArr = ##class(%DynamicArray).%FromJSON(tScores)

        // Reordenar por nuevo score y tomar top-K
        // (el Python ya devuelve ordenado)
        Set tReranked = ##class(%DynamicArray).%New()
        For i = 0:1:($Select(pK < tScoresArr.%Size() : pK, 1 : tScoresArr.%Size())-1) {
            Set tIdx = tScoresArr.%Get(i).originalIndex
            Set tItem = pCandidates.%Get(tIdx)
            Set tItem.rerankScore = tScoresArr.%Get(i).score
            Do tReranked.%Push(tItem)
        }
    } Catch ex {
        $$$LOGWARNING("Error en cross-encoder rerank: " _ ex.DisplayString())
    }
    Quit tReranked
}

/// Indexa un nuevo documento en la base de conocimiento
Method IndexDocument(pRequest As Triage.Msg.KnowledgeIndexRequest, Output pResponse As Triage.Msg.KnowledgeIndexResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.KnowledgeIndexResponse).%New()

    Try {
        // Paso 1: Registrar documento
        Set tSQL = "INSERT INTO Vector.KnowledgeDocument "
                 _ "(DocID, Title, Category, Area, Version, Status, EvidenceLevel, Author, FullText) "
                 _ "VALUES (?, ?, ?, ?, ?, 'ACTIVE', ?, ?, ?)"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.DocID, pRequest.Title, pRequest.Category,
            pRequest.Area, pRequest.Version, pRequest.EvidenceLevel,
            pRequest.Author, pRequest.FullText)

        // Paso 2: Chunking del documento (512 tokens por chunk)
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tChunks = tPython.ChunkDocument(pRequest.FullText, 512)
        Set tChunksArr = ##class(%DynamicArray).%FromJSON(tChunks)

        // Paso 3: Generar embeddings para cada chunk y almacenar
        Set tChunkCount = 0
        For i = 0:1:(tChunksArr.%Size()-1) {
            Set tChunkText = tChunksArr.%Get(i)
            Set tVector = tPython.GenerateTextEmbedding(tChunkText)

            If (tVector '= "") {
                Set tSQL = "INSERT INTO Vector.KnowledgeChunk "
                         _ "(DocID, ChunkIndex, ChunkText, Embedding, TokenCount, "
                         _ "Metadata_Area, Metadata_Category, Metadata_Version, "
                         _ "Metadata_Status, Metadata_EvidenceLevel) "
                         _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'ACTIVE', ?)"
                Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
                    pRequest.DocID, i, tChunkText, tVector, $Length(tChunkText, " "),
                    pRequest.Area, pRequest.Category, pRequest.Version,
                    pRequest.EvidenceLevel)
                Set tChunkCount = tChunkCount + 1
            }
        }

        // Actualizar contador de chunks en el documento
        Set tSQL = "UPDATE Vector.KnowledgeDocument SET TotalChunks = ? WHERE DocID = ?"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL, tChunkCount, pRequest.DocID)

        Set pResponse.Success = 1
        Set pResponse.ChunksIndexed = tChunkCount
        $$$LOGINFO("Documento indexado: " _ pRequest.DocID _ " (" _ tChunkCount _ " chunks)")

    } Catch ex {
        Set tSC = ex.AsStatus()
        Set pResponse.Success = 0
        Set pResponse.Error = ex.DisplayString()
    }

    Quit tSC
}

/// Convierte una lista separada por comas en formato SQL IN
Method QuoteList(pList As %String) As %String
{
    Set tResult = ""
    For i = 1:1:$Length(pList, ",") {
        Set tItem = $ZStrip($Piece(pList, ",", i), "<>W")
        Set tResult = tResult _ $Select(tResult '= "" : ",", 1:"") _ "'" _ tItem _ "'"
    }
    Quit tResult
}

}
