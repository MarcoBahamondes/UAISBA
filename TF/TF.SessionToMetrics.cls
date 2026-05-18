/// Data Transformation: Session -> Metrics
/// Transforma los datos de una sesion de triage completada al formato
/// requerido por el colector de metricas. Calcula latencias parciales
/// y genera el payload para Metrics.AgentPerformance.
Class Triage.TF.SessionToMetrics Extends Ens.DataTransform
{

/// Transforma una sesion completada en metricas de rendimiento
ClassMethod Transform(pSessionUUID As %String, Output pMetrics As Triage.Msg.MetricsRequest) As %Status
{
    Set tSC = $$$OK
    Set pMetrics = ##class(Triage.Msg.MetricsRequest).%New()

    Try {
        // Obtener datos de la sesion
        Set tSQL = "SELECT SessionUUID, KioscoID, Status, "
                 _ "StartedAt, IdentifiedAt, VitalsAt, ClassifiedAt, CompletedAt, "
                 _ "IdentDurationMs, VitalsDurationMs, ClassifyDurationMs, TotalDurationMs "
                 _ "FROM Triage.Session WHERE SessionUUID = ?"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)

        If 'tRS.%Next() {
            Quit $$$ERROR(5001, "Session not found: " _ pSessionUUID)
        }

        Set pMetrics.SessionUUID = pSessionUUID
        Set pMetrics.KioscoID = tRS.%Get("KioscoID")
        Set pMetrics.FlowCompleted = (tRS.%Get("Status") = "COMPLETED")
        Set pMetrics.LatencyTotal = tRS.%Get("TotalDurationMs")

        // Obtener latencia de verificacion facial
        Set tSQL = "SELECT TotalLatencyMs FROM Vector.FaceVerificationLog WHERE SessionUUID = ?"
        Set tRS2 = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)
        If tRS2.%Next() {
            Set pMetrics.LatencyFaceVerify = tRS2.%Get("TotalLatencyMs")
        }

        // Obtener latencia de clasificacion
        Set tSQL = "SELECT InferenceMs FROM Triage.Classification WHERE SessionUUID = ?"
        Set tRS2 = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)
        If tRS2.%Next() {
            Set pMetrics.LatencyClassify = tRS2.%Get("InferenceMs")
        }

        // Obtener metricas de LLM
        Set tSQL = "SELECT COUNT(*) AS Turns, SUM(LatencyMs) AS TotalLLMMs, "
                 _ "SUM(TokensUsed) AS TotalTokens "
                 _ "FROM Triage.ConversationLog WHERE SessionUUID = ? AND Role = 'ASSISTANT'"
        Set tRS2 = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)
        If tRS2.%Next() {
            Set pMetrics.LLMTurns = tRS2.%Get("Turns")
            Set pMetrics.LatencyLLM = tRS2.%Get("TotalLLMMs")
            Set pMetrics.LLMTokensOutput = tRS2.%Get("TotalTokens")
        }

        // Obtener latencia del fiscalizador
        Set tSQL = "SELECT AVG(ProcessingMs) AS AvgMs FROM Audit.FiscalLog WHERE SessionUUID = ?"
        Set tRS2 = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)
        If tRS2.%Next() {
            Set pMetrics.LatencyFiscal = tRS2.%Get("AvgMs")
        }

        // Calcular latencias faltantes por diferencia de timestamps
        Set pMetrics.LatencyVitals = tRS.%Get("VitalsDurationMs")

        // Si el flujo fallo, registrar punto de falla
        If 'pMetrics.FlowCompleted {
            Set pMetrics.FailurePoint = ..DetermineFailurePoint(pSessionUUID)
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
    }

    Quit tSC
}

/// Determina en que punto fallo el flujo
ClassMethod DetermineFailurePoint(pSessionUUID As %String) As %String
{
    // Verificar cual fue el ultimo paso exitoso
    Set tSQL = "SELECT Status FROM Triage.Session WHERE SessionUUID = ?"
    Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID)
    If tRS.%Next() {
        Set tStatus = tRS.%Get("Status")
        Quit $Case(tStatus,
            "STARTED" : "IDENTIFICATION",
            "IDENTIFIED" : "VITALS_OR_TRAKCARE",
            "VITALS" : "CLASSIFICATION",
            "CLASSIFIED" : "TRAKCARE_WRITE",
            "LOCAL_STORED" : "TRAKCARE_UNAVAILABLE",
            : "UNKNOWN")
    }
    Quit "UNKNOWN"
}

}
