/// Business Service: Entrada Manual de Datos
/// Fallback cuando los sensores automaticos fallan o cuando la enfermera
/// necesita ingresar datos directamente desde su estacion de trabajo.
Class Triage.BS.ManualEntryService Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

/// Tipo de entrada manual permitida
Property EntryMode As %String [ InitialExpression = "NURSE_STATION" ];

Parameter SETTINGS = "EntryMode:Basic";

/// Procesa una entrada manual de la enfermera
Method OnProcessInput(pInput As %RegisteredObject, pOutput As %RegisteredObject) As %Status
{
    Set tSC = $$$OK
    Try {
        // El input viene como JSON desde la estacion de enfermera
        Set tData = ##class(%DynamicObject).%FromJSON(pInput)

        // Determinar tipo de entrada manual
        Set tEntryType = tData.entryType

        If (tEntryType = "IDENTIFICATION") {
            // Identificacion manual del paciente (sin reconocimiento facial)
            Set tRequest = ##class(Triage.Msg.ManualIdentRequest).%New()
            Set tRequest.PatientRUT = tData.rut
            Set tRequest.NurseID = tData.nurseId
            Set tRequest.Reason = tData.reason
            Set tRequest.SessionUUID = tData.sessionId
            Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)
        }
        ElseIf (tEntryType = "VITALS") {
            // Signos vitales ingresados manualmente
            Set tRequest = ##class(Triage.Msg.VitalSignsResponse).%New()
            Set tRequest.HeartRate = tData.vitals.heartRate
            Set tRequest.SystolicBP = tData.vitals.systolic
            Set tRequest.DiastolicBP = tData.vitals.diastolic
            Set tRequest.Temperature = tData.vitals.temperature
            Set tRequest.SpO2 = tData.vitals.spo2
            Set tRequest.RespiratoryRate = tData.vitals.respiratoryRate
            Set tRequest.PainLevel = tData.vitals.painLevel
            Set tRequest.CaptureQuality = "MANUAL"
            Set tRequest.DeviceIDs = "MANUAL-" _ tData.nurseId
            Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)
        }
        ElseIf (tEntryType = "FULL_TRIAGE") {
            // Triage completo manual (modo de emergencia)
            Set tRequest = ##class(Triage.Msg.FullManualTriageRequest).%New()
            Set tRequest.PatientRUT = tData.rut
            Set tRequest.NurseID = tData.nurseId
            Set tRequest.ESILevel = tData.esiLevel
            Set tRequest.ChiefComplaint = tData.chiefComplaint
            Set tRequest.Notes = tData.notes
            Set tSC = ..SendRequestAsync("Triage.BP.ManualTriageProcess", tRequest)
        }

        $$$LOGINFO("Entrada manual recibida: tipo=" _ tEntryType _ " enfermera=" _ tData.nurseId)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en entrada manual: " _ ex.DisplayString())
    }

    Quit tSC
}

}
