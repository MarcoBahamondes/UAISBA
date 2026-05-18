/// Business Service: API REST del sistema de triage
/// Expone endpoints HTTP para integracion con aplicaciones externas,
/// dashboard de enfermeras y consultas de estado de cola.
Class Triage.BS.RESTAPIService Extends EnsLib.REST.Service
{

Parameter ADAPTER = "EnsLib.HTTP.InboundAdapter";

/// Puerto HTTP del servicio REST
Property Port As %Integer [ InitialExpression = 9080 ];

Parameter SETTINGS = "Port:Basic";

/// Mapa de rutas REST
XData UrlMap [ XMLNamespace = "http://www.intersystems.com/urlmap" ]
{
<Routes>
    <Route Url="/patient/:rut" Method="GET" Call="GetPatient" />
    <Route Url="/triage/start" Method="POST" Call="StartTriage" />
    <Route Url="/triage/classify" Method="POST" Call="ClassifyTriage" />
    <Route Url="/triage/session/:uuid" Method="GET" Call="GetSession" />
    <Route Url="/triage/override" Method="POST" Call="RegisterOverride" />
    <Route Url="/queue/status" Method="GET" Call="GetQueueStatus" />
    <Route Url="/health" Method="GET" Call="HealthCheck" />
    <Route Url="/metrics" Method="GET" Call="GetMetrics" />
</Routes>
}

/// GET /patient/:rut - Obtener datos del paciente
ClassMethod GetPatient(pRUT As %String) As %Status
{
    Set tSC = $$$OK
    Try {
        // Buscar paciente en tabla local
        Set tSQL = "SELECT ID, RUT, FirstName, LastName, DateOfBirth, Gender, "
                 _ "IsFrequent, LastVisitDate FROM Patient.Demographics WHERE RUT = ?"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pRUT)

        If tRS.%Next() {
            Set tResponse = {}
            Set tResponse.rut = tRS.%Get("RUT")
            Set tResponse.firstName = tRS.%Get("FirstName")
            Set tResponse.lastName = tRS.%Get("LastName")
            Set tResponse.dateOfBirth = tRS.%Get("DateOfBirth")
            Set tResponse.gender = tRS.%Get("Gender")
            Set tResponse.isFrequent = tRS.%Get("IsFrequent")
            Set tResponse.lastVisit = tRS.%Get("LastVisitDate")
            Do ..WriteJSONResponse(tResponse, 200)
        } Else {
            Do ..WriteErrorResponse("Paciente no encontrado", 404)
        }
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// POST /triage/start - Iniciar triage manual (desde app de enfermera)
ClassMethod StartTriage() As %Status
{
    Set tSC = $$$OK
    Try {
        Set tBody = ##class(%DynamicObject).%FromJSON(%request.Content)
        Set tRequest = ##class(Triage.Msg.TriageStartRequest).%New()
        Set tRequest.KioscoID = tBody.kioscoId
        Set tRequest.EventType = "MANUAL_START"
        Set tRequest.PatientRUT = tBody.rut
        Set tRequest.Timestamp = $ZDateTime($Horolog, 3, 1)

        // Enviar al orquestador
        Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)

        Set tResponse = {}
        Set tResponse.status = "started"
        Set tResponse.sessionId = tRequest.SessionUUID
        Do ..WriteJSONResponse(tResponse, 201)
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// POST /triage/classify - Solicitar clasificacion ESI
ClassMethod ClassifyTriage() As %Status
{
    Set tSC = $$$OK
    Try {
        Set tBody = ##class(%DynamicObject).%FromJSON(%request.Content)
        Set tRequest = ##class(Triage.Msg.ClassifyRequest).%New()
        Set tRequest.SessionUUID = tBody.sessionId
        Set tRequest.VitalsJSON = tBody.vitals.%ToJSON()
        Set tRequest.SymptomsJSON = tBody.symptoms.%ToJSON()

        Set tSC = ..SendRequestSync("Triage.BP.MainProcess", tRequest, .tResponse)

        Set tOut = {}
        Set tOut.esiLevel = tResponse.ESILevel
        Set tOut.confidence = tResponse.Confidence
        Set tOut.explanation = tResponse.Explanation
        Do ..WriteJSONResponse(tOut, 200)
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// GET /triage/session/:uuid - Estado de una sesion
ClassMethod GetSession(pUUID As %String) As %Status
{
    Set tSC = $$$OK
    Try {
        Set tSQL = "SELECT SessionUUID, Status, ESILevel, ESIConfidence, "
                 _ "WasOverridden, TotalDurationMs, StartedAt, CompletedAt "
                 _ "FROM Triage.Session WHERE SessionUUID = ?"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pUUID)
        If tRS.%Next() {
            Set tResponse = {}
            Set tResponse.sessionId = tRS.%Get("SessionUUID")
            Set tResponse.status = tRS.%Get("Status")
            Set tResponse.esiLevel = tRS.%Get("ESILevel")
            Set tResponse.confidence = tRS.%Get("ESIConfidence")
            Set tResponse.overridden = tRS.%Get("WasOverridden")
            Set tResponse.durationMs = tRS.%Get("TotalDurationMs")
            Set tResponse.startedAt = tRS.%Get("StartedAt")
            Set tResponse.completedAt = tRS.%Get("CompletedAt")
            Do ..WriteJSONResponse(tResponse, 200)
        } Else {
            Do ..WriteErrorResponse("Sesion no encontrada", 404)
        }
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// POST /triage/override - Registrar override de enfermera
ClassMethod RegisterOverride() As %Status
{
    Set tSC = $$$OK
    Try {
        Set tBody = ##class(%DynamicObject).%FromJSON(%request.Content)
        Set tRequest = ##class(Triage.Msg.OverrideRequest).%New()
        Set tRequest.SessionUUID = tBody.sessionId
        Set tRequest.NurseID = tBody.nurseId
        Set tRequest.NewESI = tBody.newEsi
        Set tRequest.Reason = tBody.reason
        Set tRequest.Category = tBody.category

        Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)

        Set tResponse = {}
        Set tResponse.status = "override_registered"
        Do ..WriteJSONResponse(tResponse, 200)
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// GET /queue/status - Estado de la cola de espera
ClassMethod GetQueueStatus() As %Status
{
    Set tSC = $$$OK
    Try {
        Set tSQL = "SELECT ESILevel, COUNT(*) AS Count, "
                 _ "AVG(DATEDIFF('minute', StartedAt, CURRENT_TIMESTAMP)) AS AvgWaitMin "
                 _ "FROM Triage.Session WHERE Status = 'COMPLETED' "
                 _ "AND CompletedAt > DATEADD('hour', -4, CURRENT_TIMESTAMP) "
                 _ "GROUP BY ESILevel ORDER BY ESILevel"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL)

        Set tResponse = {}
        Set tQueue = []
        While tRS.%Next() {
            Set tItem = {}
            Set tItem.esiLevel = tRS.%Get("ESILevel")
            Set tItem.count = tRS.%Get("Count")
            Set tItem.avgWaitMin = tRS.%Get("AvgWaitMin")
            Do tQueue.%Push(tItem)
        }
        Set tResponse.queue = tQueue
        Set tResponse.timestamp = $ZDateTime($Horolog, 3, 1)
        Do ..WriteJSONResponse(tResponse, 200)
    } Catch ex {
        Do ..WriteErrorResponse(ex.DisplayString(), 500)
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// GET /health - Health check del sistema
ClassMethod HealthCheck() As %Status
{
    Set tResponse = {}
    Set tResponse.status = "healthy"
    Set tResponse.timestamp = $ZDateTime($Horolog, 3, 1)
    Set tResponse.version = "1.0.0"
    Do ..WriteJSONResponse(tResponse, 200)
    Quit $$$OK
}

/// GET /metrics - Metricas para Prometheus
ClassMethod GetMetrics() As %Status
{
    // Formato Prometheus text exposition
    Set tMetrics = ""
    Set tSQL = "SELECT COUNT(*) AS Total FROM Triage.Session WHERE "
             _ "StartedAt > DATEADD('hour', -1, CURRENT_TIMESTAMP)"
    Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL)
    If tRS.%Next() {
        Set tMetrics = tMetrics _ "triage_sessions_last_hour " _ tRS.%Get("Total") _ $Char(10)
    }
    Do %response.SetHeader("Content-Type", "text/plain")
    Write tMetrics
    Quit $$$OK
}

/// Escribe respuesta JSON
ClassMethod WriteJSONResponse(pData As %DynamicObject, pStatus As %Integer)
{
    Set %response.Status = pStatus
    Set %response.ContentType = "application/json"
    Write pData.%ToJSON()
}

/// Escribe respuesta de error
ClassMethod WriteErrorResponse(pMessage As %String, pStatus As %Integer)
{
    Set tError = {}
    Set tError.error = pMessage
    Set tError.status = pStatus
    Do ..WriteJSONResponse(tError, pStatus)
}

}
