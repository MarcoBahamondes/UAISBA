/// Business Service: Listener de mensajes HL7 desde TrakCare
/// Recibe mensajes ADT (admision, alta, transferencia) y notificaciones
/// de actualizacion de datos del paciente desde TrakCare HIS.
Class Triage.BS.HL7Listener Extends EnsLib.HL7.Service.TCPService
{

Parameter ADAPTER = "EnsLib.HL7.Adapter.TCPInboundAdapter";

/// Puerto TCP para recibir mensajes HL7 MLLP
Property Port As %Integer [ InitialExpression = 2575 ];

/// Schema HL7 a utilizar
Property MessageSchemaCategory As %String [ InitialExpression = "2.5" ];

/// Charset para mensajes entrantes
Property Charset As %String [ InitialExpression = "UTF-8" ];

Parameter SETTINGS = "Port:Basic,MessageSchemaCategory:Basic,Charset:Basic";

/// Procesa un mensaje HL7 entrante de TrakCare
Method OnProcessInput(pInput As EnsLib.HL7.Message, pOutput As EnsLib.HL7.Message) As %Status
{
    Set tSC = $$$OK
    Try {
        // Identificar tipo de mensaje
        Set tMsgType = pInput.GetValueAt("MSH:9.1")
        Set tTrigger = pInput.GetValueAt("MSH:9.2")
        Set tMsgID = pInput.GetValueAt("MSH:10")

        $$$LOGINFO("HL7 recibido: " _ tMsgType _ "^" _ tTrigger _ " ID:" _ tMsgID)

        // Enrutar segun tipo de mensaje
        If (tMsgType = "ADT") {
            // Mensajes de admision/alta/transferencia
            Set tSC = ..ProcessADTMessage(pInput, tTrigger)
        }
        ElseIf (tMsgType = "ORU") {
            // Resultados de laboratorio
            Set tSC = ..ProcessORUMessage(pInput)
        }
        ElseIf (tMsgType = "ADR") {
            // Respuesta a query de paciente
            Set tSC = ..ProcessADRMessage(pInput)
        }
        Else {
            $$$LOGWARNING("Tipo de mensaje HL7 no soportado: " _ tMsgType _ "^" _ tTrigger)
        }

        // Generar ACK
        Set pOutput = ..GenerateACK(pInput, tSC)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error procesando HL7: " _ ex.DisplayString())
        Set pOutput = ..GenerateNAK(pInput, ex.DisplayString())
    }

    Quit tSC
}

/// Procesa mensajes ADT (Admit/Discharge/Transfer)
Method ProcessADTMessage(pHL7 As EnsLib.HL7.Message, pTrigger As %String) As %Status
{
    Set tSC = $$$OK
    Try {
        // Extraer datos del paciente del segmento PID
        Set tRequest = ##class(Triage.Msg.PatientUpdateRequest).%New()
        Set tRequest.RUT = pHL7.GetValueAt("PID:3.1")
        Set tRequest.FirstName = pHL7.GetValueAt("PID:5.2")
        Set tRequest.LastName = pHL7.GetValueAt("PID:5.1")
        Set tRequest.DateOfBirth = pHL7.GetValueAt("PID:7")
        Set tRequest.Gender = pHL7.GetValueAt("PID:8")
        Set tRequest.TriggerEvent = pTrigger
        Set tRequest.SourceMessage = pHL7

        // Enviar para procesamiento
        Set tSC = ..SendRequestAsync("Triage.BP.PatientSync", tRequest)

    } Catch ex {
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// Procesa mensajes ORU (resultados de laboratorio)
Method ProcessORUMessage(pHL7 As EnsLib.HL7.Message) As %Status
{
    Set tSC = $$$OK
    // Almacenar resultado para referencia durante triage
    Set tRequest = ##class(Triage.Msg.LabResultRequest).%New()
    Set tRequest.PatientRUT = pHL7.GetValueAt("PID:3.1")
    Set tRequest.ResultData = pHL7
    Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)
    Quit tSC
}

/// Procesa mensajes ADR (respuesta a query)
Method ProcessADRMessage(pHL7 As EnsLib.HL7.Message) As %Status
{
    // Las respuestas ADR se manejan como callbacks del BO.TrakCareQuery
    Quit $$$OK
}

/// Genera un ACK positivo
Method GenerateACK(pOriginal As EnsLib.HL7.Message, pStatus As %Status) As EnsLib.HL7.Message
{
    Set tACK = ##class(EnsLib.HL7.Message).%New()
    // MSH
    Do tACK.SetValueAt("ACK", "MSH:9.1")
    Do tACK.SetValueAt(pOriginal.GetValueAt("MSH:9.2"), "MSH:9.2")
    Do tACK.SetValueAt(pOriginal.GetValueAt("MSH:10"), "MSH:10")
    // MSA
    Do tACK.SetValueAt("AA", "MSA:1")  // Application Accept
    Do tACK.SetValueAt(pOriginal.GetValueAt("MSH:10"), "MSA:2")
    Quit tACK
}

/// Genera un NAK (negative acknowledgement)
Method GenerateNAK(pOriginal As EnsLib.HL7.Message, pError As %String) As EnsLib.HL7.Message
{
    Set tACK = ##class(EnsLib.HL7.Message).%New()
    Do tACK.SetValueAt("ACK", "MSH:9.1")
    Do tACK.SetValueAt(pOriginal.GetValueAt("MSH:10"), "MSH:10")
    Do tACK.SetValueAt("AE", "MSA:1")  // Application Error
    Do tACK.SetValueAt(pOriginal.GetValueAt("MSH:10"), "MSA:2")
    Do tACK.SetValueAt(pError, "MSA:3")
    Quit tACK
}

}
