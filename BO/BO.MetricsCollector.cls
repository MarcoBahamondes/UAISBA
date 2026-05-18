/// Business Operation: Colector de Metricas
/// Registra metricas operacionales, de negocio y de rendimiento
/// del sistema de triage. Alimenta dashboards Grafana y genera
/// alertas cuando los KPIs estan fuera de umbral.
Class Triage.BO.MetricsCollector Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// SLA objetivo para triage completo (milisegundos)
Property SLATriageMs As %Integer [ InitialExpression = 180000 ];

/// SLA objetivo para verificacion facial (milisegundos)
Property SLAFaceMs As %Integer [ InitialExpression = 2000 ];

/// SLA objetivo para clasificacion ML (milisegundos)
Property SLAClassifyMs As %Integer [ InitialExpression = 5000 ];

/// Umbral de override rate para generar alerta (%)
Property OverrideRateAlertThreshold As %Numeric [ InitialExpression = 20 ];

Parameter SETTINGS = "SLATriageMs:Basic,SLAFaceMs:Basic,SLAClassifyMs:Basic,OverrideRateAlertThreshold:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.MetricsRequest">
        <Method>RecordMetrics</Method>
    </MapItem>
    <MapItem MessageType="Triage.Msg.HealthCheckRequest">
        <Method>RecordSystemHealth</Method>
    </MapItem>
</MapItems>
}

/// Registra metricas de rendimiento de una sesion de triage
Method RecordMetrics(pRequest As Triage.Msg.MetricsRequest, Output pResponse As Ens.Response) As %Status
{
    Set tSC = $$$OK
    Try {
        // Insertar metricas de performance
        Set tSQL = "INSERT INTO Metrics.AgentPerformance "
                 _ "(SessionUUID, KioscoID, LatencyFaceVerify, LatencyTrakCareRead, "
                 _ "LatencyVitals, LatencyLLM, LatencyClassify, LatencyTrakCareWrite, "
                 _ "LatencyFiscal, LatencyTotal, LLMTokensInput, LLMTokensOutput, "
                 _ "LLMTurns, FlowCompleted, FailurePoint, RetriesNeeded) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"

        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.SessionUUID, pRequest.KioscoID,
            pRequest.LatencyFaceVerify, pRequest.LatencyTrakCareRead,
            pRequest.LatencyVitals, pRequest.LatencyLLM,
            pRequest.LatencyClassify, pRequest.LatencyTrakCareWrite,
            pRequest.LatencyFiscal, pRequest.LatencyTotal,
            pRequest.LLMTokensInput, pRequest.LLMTokensOutput,
            pRequest.LLMTurns, pRequest.FlowCompleted,
            pRequest.FailurePoint, pRequest.RetriesNeeded)

        // Verificar SLAs
        Do ..CheckSLA(pRequest.SessionUUID, "TRIAGE_TOTAL", pRequest.LatencyTotal, ..SLATriageMs)
        Do ..CheckSLA(pRequest.SessionUUID, "FACE_VERIFY", pRequest.LatencyFaceVerify, ..SLAFaceMs)
        Do ..CheckSLA(pRequest.SessionUUID, "ESI_CLASSIFY", pRequest.LatencyClassify, ..SLAClassifyMs)

        // Verificar override rate (ultimas 50 sesiones)
        Do ..CheckOverrideRate()

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error registrando metricas: " _ ex.DisplayString())
    }
    Quit tSC
}

/// Registra estado de salud del sistema (llamado cada 60 segundos)
Method RecordSystemHealth(pRequest As Triage.Msg.HealthCheckRequest, Output pResponse As Ens.Response) As %Status
{
    Set tSC = $$$OK
    Try {
        Set tSQL = "INSERT INTO Metrics.SystemHealth "
                 _ "(IRISStatus, IRISCPUPercent, IRISMemoryMB, IRISConnections, IRISQueueDepth, "
                 _ "TrakCareStatus, TrakCareLatencyMs, TrakCarePendingSync, "
                 _ "KioscosActive, KioscosTotal, KioscosInError, "
                 _ "ModelStatus, ModelInferenceAvgMs, "
                 _ "LLMStatus, LLMLatencyAvgMs, LLMErrorRate) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"

        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.IRISStatus, pRequest.IRISCPUPercent,
            pRequest.IRISMemoryMB, pRequest.IRISConnections,
            pRequest.IRISQueueDepth,
            pRequest.TrakCareStatus, pRequest.TrakCareLatencyMs,
            pRequest.TrakCarePendingSync,
            pRequest.KioscosActive, pRequest.KioscosTotal, pRequest.KioscosInError,
            pRequest.ModelStatus, pRequest.ModelInferenceAvgMs,
            pRequest.LLMStatus, pRequest.LLMLatencyAvgMs, pRequest.LLMErrorRate)

        // Alertas de degradacion
        If (pRequest.IRISStatus '= "UP") {
            Do ..GenerateAlert("SYSTEM_DEGRADED", "CRITICAL", "MetricsCollector",
                "IRIS reporta estado: " _ pRequest.IRISStatus,
                "IRISStatus", pRequest.IRISStatus, "UP")
        }
        If (pRequest.TrakCareStatus '= "UP") {
            Do ..GenerateAlert("TRAKCARE_DOWN", "HIGH", "MetricsCollector",
                "TrakCare no disponible. Pending sync: " _ pRequest.TrakCarePendingSync,
                "TrakCareStatus", pRequest.TrakCareStatus, "UP")
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// Verifica si una operacion cumple su SLA y registra
Method CheckSLA(pSessionUUID As %String, pOperation As %String, pActualMs As %Integer, pTargetMs As %Integer)
{
    If (pActualMs = "") { Quit }
    Set tMet = (pActualMs <= pTargetMs)

    Set tSQL = "INSERT INTO Metrics.SLATracking "
             _ "(OperationName, SLATargetMs, ActualMs, SLAMet, SessionUUID, PeriodDate) "
             _ "VALUES (?, ?, ?, ?, ?, CURRENT_DATE)"
    Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
        pOperation, pTargetMs, pActualMs, tMet, pSessionUUID)

    If ('tMet) {
        $$$LOGWARNING("SLA breach: " _ pOperation _ " took " _ pActualMs _ "ms (target: " _ pTargetMs _ "ms)")
        Do ..GenerateAlert("SLA_BREACH", "MEDIUM", "SLAMonitor",
            pOperation _ " excedio SLA: " _ pActualMs _ "ms vs " _ pTargetMs _ "ms",
            pOperation _ "_latency", pActualMs, pTargetMs)
    }
}

/// Verifica la tasa de override reciente
Method CheckOverrideRate()
{
    Set tSQL = "SELECT "
             _ "COUNT(CASE WHEN WasOverridden = 1 THEN 1 END) * 100.0 / COUNT(*) AS Rate "
             _ "FROM (SELECT WasOverridden FROM Triage.Session "
             _ "WHERE Status = 'COMPLETED' ORDER BY CompletedAt DESC FETCH FIRST 50 ROWS ONLY)"
    Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL)
    If tRS.%Next() {
        Set tRate = tRS.%Get("Rate")
        If (tRate > ..OverrideRateAlertThreshold) {
            Do ..GenerateAlert("DRIFT", "HIGH", "ModelMonitor",
                "Override rate: " _ $Normalize(tRate, 1) _ "% (umbral: " _ ..OverrideRateAlertThreshold _ "%)",
                "override_rate", tRate, ..OverrideRateAlertThreshold)
        }
    }
}

/// Genera una alerta en el sistema
Method GenerateAlert(pType As %String, pSeverity As %String, pSource As %String, pMessage As %String, pMetric As %String, pValue As %String, pThreshold As %String)
{
    Set tSQL = "INSERT INTO Metrics.AlertHistory "
             _ "(AlertType, Severity, Source, Message, MetricName, MetricValue, ThresholdValue) "
             _ "VALUES (?, ?, ?, ?, ?, ?, ?)"
    Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
        pType, pSeverity, pSource, pMessage, pMetric, pValue, pThreshold)
    $$$LOGWARNING("ALERT [" _ pSeverity _ "] " _ pType _ ": " _ pMessage)
}

}
