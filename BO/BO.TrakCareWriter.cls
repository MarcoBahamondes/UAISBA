/// Business Operation: Escritura en TrakCare
/// Envia el resultado del triage como un mensaje HL7 ADT^A04
/// (registro de paciente ambulatorio) a TrakCare. Maneja ACK/NAK
/// y reintentos con backoff exponencial.
Class Triage.BO.TrakCareWriter Extends Ens.BusinessOperation
{

Parameter ADAPTER = "EnsLib.HL7.Adapter.TCPOutboundAdapter";

/// Host TrakCare
Property TrakCareHost As %String [ InitialExpression = "trakcare.hospital.local" ];

/// Puerto TCP
Property TrakCarePort As %Integer [ InitialExpression = 2576 ];

/// Timeout para ACK (segundos)
Property ACKTimeout As %Integer [ InitialExpression = 5 ];

/// Maximo de reintentos
Property MaxRetries As %Integer [ InitialExpression = 3 ];

/// Backoff base entre reintentos (segundos)
Property BackoffBase As %Integer [ InitialExpression = 2 ];

Parameter SETTINGS = "TrakCareHost:Basic,TrakCarePort:Basic,ACKTimeout:Basic,MaxRetries:Basic,BackoffBase:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.TrakCareWriteRequest">
        <Method>WriteTriageResult</Method>
    </MapItem>
</MapItems>
}

/// Escribe el resultado del triage en TrakCare via HL7 ADT^A04
Method WriteTriageResult(pRequest As Triage.Msg.TrakCareWriteRequest, Output pResponse As Triage.Msg.TrakCareWriteResponse) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.TrakCareWriteResponse).%New()
    Set pResponse.ACK = 0

    Try {
        // Construir mensaje HL7 ADT^A04
        Set tHL7 = ..BuildADT_A04(pRequest)

        // Enviar con reintentos
        Set tRetry = 0
        Set tSuccess = 0

        While ('tSuccess && (tRetry <= ..MaxRetries)) {
            Set tSC = ..Adapter.SendMessageSync(tHL7, .tACK, ..ACKTimeout)

            If $$$ISOK(tSC) && $IsObject(tACK) {
                Set tACKCode = tACK.GetValueAt("MSA:1")

                If (tACKCode = "AA") || (tACKCode = "CA") {
                    // Application Accept o Commit Accept
                    Set tSuccess = 1
                    Set pResponse.ACK = 1
                    Set pResponse.TrakCareRegID = tACK.GetValueAt("MSA:3")
                    $$$LOGINFO("TrakCare ACK recibido para sesion: " _ pRequest.SessionUUID)
                } ElseIf (tACKCode = "AE") || (tACKCode = "AR") {
                    // Application Error o Reject - no reintentar
                    Set pResponse.ErrorMessage = tACK.GetValueAt("MSA:3")
                    $$$LOGERROR("TrakCare NAK: " _ pResponse.ErrorMessage)
                    Quit
                }
            } Else {
                // Timeout o error de red - reintentar con backoff
                Set tRetry = tRetry + 1
                If (tRetry <= ..MaxRetries) {
                    Set tWait = ..BackoffBase * (2 ** (tRetry - 1))
                    $$$LOGWARNING("TrakCare timeout. Reintento " _ tRetry _ "/" _ ..MaxRetries _ " en " _ tWait _ "s")
                    Hang tWait
                }
            }
        }

        If ('tSuccess) {
            Set pResponse.ACK = 0
            Set pResponse.ErrorMessage = "Max retries exceeded (" _ ..MaxRetries _ ")"
            $$$LOGERROR("TrakCare: max reintentos excedido para sesion " _ pRequest.SessionUUID)

            // Registrar en audit
            Do ##class(Triage.Util.AuditWriter).LogDecision(
                pRequest.SessionUUID, "FALLBACK", "SYSTEM",
                "TrakCare no disponible despues de " _ ..MaxRetries _ " reintentos",
                "Triage.Rules.HandleTrakCareTimeout")
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
        Set pResponse.ACK = 0
        Set pResponse.ErrorMessage = ex.DisplayString()
        $$$LOGERROR("Excepcion en TrakCareWriter: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Construye el mensaje HL7 ADT^A04 con los datos del triage
Method BuildADT_A04(pRequest As Triage.Msg.TrakCareWriteRequest) As EnsLib.HL7.Message
{
    Set tHL7 = ##class(EnsLib.HL7.Message).%New()

    // MSH - Message Header
    Do tHL7.SetValueAt("TRIAGE_IRIS", "MSH:3")
    Do tHL7.SetValueAt("TRIAGE", "MSH:4")
    Do tHL7.SetValueAt("TRAKCARE", "MSH:5")
    Do tHL7.SetValueAt("HOSPITAL", "MSH:6")
    Do tHL7.SetValueAt($ZDateTime($Horolog, 3, 1), "MSH:7")
    Do tHL7.SetValueAt("ADT^A04", "MSH:9")
    Do tHL7.SetValueAt(pRequest.SessionUUID, "MSH:10")
    Do tHL7.SetValueAt("P", "MSH:11")  // Processing: Production
    Do tHL7.SetValueAt("2.5", "MSH:12")

    // EVN - Event Type
    Do tHL7.SetValueAt("A04", "EVN:1")
    Do tHL7.SetValueAt($ZDateTime($Horolog, 3, 1), "EVN:2")

    // PID - Patient Identification
    Do tHL7.SetValueAt(pRequest.PatientRUT, "PID:3.1")

    // PV1 - Patient Visit
    Do tHL7.SetValueAt("E", "PV1:2")           // Emergency
    Do tHL7.SetValueAt("ER", "PV1:3")          // Emergency Room
    Do tHL7.SetValueAt(pRequest.ESILevel, "PV1:18")  // Patient Type = ESI Level

    // DG1 - Diagnosis (ESI como clasificacion)
    Do tHL7.SetValueAt("ESI-" _ pRequest.ESILevel, "DG1:3.1")
    Do tHL7.SetValueAt("Emergency Severity Index Level " _ pRequest.ESILevel, "DG1:3.2")
    Do tHL7.SetValueAt("ESI", "DG1:3.3")

    // OBX - Observation (confianza del modelo)
    If $IsObject(pRequest.Classification) {
        Do tHL7.SetValueAt("NM", "OBX:2")
        Do tHL7.SetValueAt("AI_CONFIDENCE", "OBX:3.1")
        Do tHL7.SetValueAt(pRequest.Classification.Confidence, "OBX:5")
        Do tHL7.SetValueAt("%", "OBX:6")
    }

    Quit tHL7
}

}
