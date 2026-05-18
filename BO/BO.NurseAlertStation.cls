/// Business Operation: Estacion de Alertas de Enfermera
/// Envia notificaciones a la estacion de trabajo de enfermeria,
/// gestiona confirmaciones de ESI 1-2, y maneja la cola de
/// revisiones pendientes.
Class Triage.BO.NurseAlertStation Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// URL del WebSocket de alertas de enfermera
Property WebSocketURL As %String [ InitialExpression = "ws://nurse-station.local:8081/alerts" ];

/// Timeout para respuesta de enfermera (segundos)
Property NurseResponseTimeout As %Integer [ InitialExpression = 300 ];

/// Canal de notificacion por defecto
Property DefaultChannel As %String [ InitialExpression = "SCREEN" ];

Parameter SETTINGS = "WebSocketURL:Basic,NurseResponseTimeout:Basic,DefaultChannel:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.ManualIdentRequest">
        <Method>RequestManualIdentification</Method>
    </MapItem>
    <MapItem MessageType="Triage.Msg.NurseConfirmRequest">
        <Method>RequestNurseConfirmation</Method>
    </MapItem>
    <MapItem MessageType="Triage.Msg.NurseReviewRequest">
        <Method>QueueForReview</Method>
    </MapItem>
</MapItems>
}

/// Solicita identificacion manual del paciente a la enfermera
Method RequestManualIdentification(pRequest As Triage.Msg.ManualIdentRequest, Output pResponse As Triage.Msg.ManualIdentResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.ManualIdentResponse).%New()

    Try {
        // Enviar alerta a pantalla de enfermera
        Set tAlert = {}
        Set tAlert.type = "MANUAL_IDENTIFICATION"
        Set tAlert.sessionId = pRequest.SessionUUID
        Set tAlert.reason = pRequest.Reason
        Set tAlert.suggestedRUT = pRequest.SuggestedRUT
        Set tAlert.timestamp = $ZDateTime($Horolog, 3, 1)
        Set tAlert.priority = "MEDIUM"

        Set tSC = ..SendWebSocketAlert(tAlert)

        // Esperar respuesta de la enfermera (sincrono con timeout)
        Set tResponseData = ..WaitForNurseResponse(pRequest.SessionUUID, "IDENTIFICATION", ..NurseResponseTimeout)

        If (tResponseData '= "") {
            Set tObj = ##class(%DynamicObject).%FromJSON(tResponseData)
            Set pResponse.PatientRUT = tObj.rut
            Set pResponse.NurseID = tObj.nurseId
            Set pResponse.Confirmed = 1
            $$$LOGINFO("Identificacion manual completada por enfermera " _ tObj.nurseId)
        } Else {
            // Timeout: escalar
            $$$LOGWARNING("Timeout esperando identificacion manual para sesion " _ pRequest.SessionUUID)
            Set pResponse.Confirmed = 0
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en solicitud de identificacion manual: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Solicita confirmacion de enfermera para ESI 1-2 (CRITICO)
Method RequestNurseConfirmation(pRequest As Triage.Msg.NurseConfirmRequest, Output pResponse As Triage.Msg.NurseConfirmResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.NurseConfirmResponse).%New()

    Try {
        // Alerta critica con sonido
        Set tAlert = {}
        Set tAlert.type = "ESI_CONFIRMATION_REQUIRED"
        Set tAlert.sessionId = pRequest.SessionUUID
        Set tAlert.esiLevel = pRequest.ESILevel
        Set tAlert.confidence = pRequest.Confidence
        Set tAlert.urgency = pRequest.Urgency
        Set tAlert.timestamp = $ZDateTime($Horolog, 3, 1)
        Set tAlert.priority = "CRITICAL"
        Set tAlert.sound = "URGENT_ALERT"

        Set tSC = ..SendWebSocketAlert(tAlert)

        // Esperar confirmacion (timeout mas largo para criticos)
        Set tTimeout = ..NurseResponseTimeout
        Set tResponseData = ..WaitForNurseResponse(pRequest.SessionUUID, "ESI_CONFIRM", tTimeout)

        If (tResponseData '= "") {
            Set tObj = ##class(%DynamicObject).%FromJSON(tResponseData)
            Set pResponse.ConfirmedESI = tObj.confirmedEsi
            Set pResponse.NurseID = tObj.nurseId
            Set pResponse.WasOverridden = (tObj.confirmedEsi '= pRequest.ESILevel)

            // Si hubo override, registrar
            If pResponse.WasOverridden {
                Do ..RegisterOverride(pRequest.SessionUUID, pRequest.ESILevel,
                    tObj.confirmedEsi, tObj.nurseId, tObj.reason)
            }

            $$$LOGINFO("ESI " _ pRequest.ESILevel _ " confirmado como ESI " _ pResponse.ConfirmedESI _ " por " _ tObj.nurseId)
        } Else {
            // Timeout en critico: escalar a jefe de turno
            $$$LOGWARNING("TIMEOUT en confirmacion ESI critica. Escalando.")
            Do ..EscalateToSupervisor(pRequest)
            Set pResponse.ConfirmedESI = pRequest.ESILevel  // Mantener original
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en confirmacion de enfermera: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Agrega a cola de revision (no critico, asincrono)
Method QueueForReview(pRequest As Triage.Msg.NurseReviewRequest, Output pResponse As Ens.Response) As %Status
{
    Set tSC = $$$OK
    Try {
        Set tAlert = {}
        Set tAlert.type = "REVIEW_REQUESTED"
        Set tAlert.sessionId = pRequest.SessionUUID
        Set tAlert.esiLevel = pRequest.ESILevel
        Set tAlert.confidence = pRequest.Confidence
        Set tAlert.timestamp = $ZDateTime($Horolog, 3, 1)
        Set tAlert.priority = "LOW"

        Set tSC = ..SendWebSocketAlert(tAlert)
        $$$LOGINFO("Sesion agregada a cola de revision: " _ pRequest.SessionUUID)
    } Catch ex {
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// Envia alerta via WebSocket a la estacion de enfermera
Method SendWebSocketAlert(pAlert As %DynamicObject) As %Status
{
    Set tSC = $$$OK
    Try {
        Set tHTTP = ##class(%Net.HttpRequest).%New()
        Set tHTTP.ContentType = "application/json"
        Do tHTTP.EntityBody.Write(pAlert.%ToJSON())
        // En produccion: WebSocket. Aqui usamos HTTP POST como fallback
        Set tSC = tHTTP.Post(..WebSocketURL)
    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGWARNING("Error enviando WebSocket alert: " _ ex.DisplayString())
    }
    Quit tSC
}

/// Espera respuesta de la enfermera (polling con timeout)
Method WaitForNurseResponse(pSessionUUID As %String, pType As %String, pTimeout As %Integer) As %String
{
    // En produccion: escucha en cola de mensajes o callback
    // Implementacion simplificada con polling a tabla
    Set tEnd = $ZHorolog + pTimeout
    While ($ZHorolog < tEnd) {
        Set tSQL = "SELECT ResponseData FROM Triage.NurseResponses "
                 _ "WHERE SessionUUID = ? AND ResponseType = ? AND Processed = 0"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID, pType)
        If tRS.%Next() {
            Set tData = tRS.%Get("ResponseData")
            // Marcar como procesada
            Set tSQL = "UPDATE Triage.NurseResponses SET Processed = 1 WHERE SessionUUID = ? AND ResponseType = ?"
            Do ##class(%SQL.Statement).%ExecDirect(, tSQL, pSessionUUID, pType)
            Quit tData
        }
        Hang 2  // Poll cada 2 segundos
    }
    Quit ""
}

/// Registra un override en la tabla de auditoria
Method RegisterOverride(pSessionUUID As %String, pSystemESI As %Integer, pNurseESI As %Integer, pNurseID As %String, pReason As %String)
{
    Set tSQL = "INSERT INTO Audit.OverrideLog "
             _ "(SessionUUID, NurseID, SystemESI, SystemConfidence, NurseESI, Reason) "
             _ "VALUES (?, ?, ?, 0, ?, ?)"
    Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
        pSessionUUID, pNurseID, pSystemESI, pNurseESI, pReason)
}

/// Escala alerta al supervisor de turno
Method EscalateToSupervisor(pRequest As Triage.Msg.NurseConfirmRequest)
{
    Set tAlert = {}
    Set tAlert.type = "ESCALATION"
    Set tAlert.sessionId = pRequest.SessionUUID
    Set tAlert.message = "ESI " _ pRequest.ESILevel _ " sin confirmacion. Requiere atencion inmediata."
    Set tAlert.priority = "CRITICAL"
    Do ..SendWebSocketAlert(tAlert)
}

}
