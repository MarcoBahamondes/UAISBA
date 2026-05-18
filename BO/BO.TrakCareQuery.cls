/// Business Operation: Consulta de Datos en TrakCare
/// Envia mensajes HL7 QRY a TrakCare para obtener datos del paciente:
/// datos demograficos, historial clinico, alergias, medicamentos activos.
Class Triage.BO.TrakCareQuery Extends Ens.BusinessOperation
{

Parameter ADAPTER = "EnsLib.HL7.Adapter.TCPOutboundAdapter";

/// Host de TrakCare HL7
Property TrakCareHost As %String [ InitialExpression = "trakcare.hospital.local" ];

/// Puerto TCP HL7
Property TrakCarePort As %Integer [ InitialExpression = 2575 ];

/// Timeout para respuesta de TrakCare (segundos)
Property QueryTimeout As %Integer [ InitialExpression = 10 ];

/// Nombre de la aplicacion emisora
Property SendingApp As %String [ InitialExpression = "TRIAGE_IRIS" ];

Parameter SETTINGS = "TrakCareHost:Basic,TrakCarePort:Basic,QueryTimeout:Basic,SendingApp:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.TrakCareQueryRequest">
        <Method>QueryPatient</Method>
    </MapItem>
</MapItems>
}

/// Consulta datos completos del paciente en TrakCare
Method QueryPatient(pRequest As Triage.Msg.TrakCareQueryRequest, Output pResponse As Triage.Msg.PatientData) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.PatientData).%New()

    Try {
        // Construir mensaje HL7 QRY^A19 (Patient Query)
        Set tHL7 = ##class(EnsLib.HL7.Message).%New()

        // MSH - Message Header
        Do tHL7.SetValueAt(..SendingApp, "MSH:3")
        Do tHL7.SetValueAt("TRAKCARE", "MSH:5")
        Do tHL7.SetValueAt($ZDateTime($Horolog, 3, 1), "MSH:7")
        Do tHL7.SetValueAt("QRY^A19", "MSH:9")
        Do tHL7.SetValueAt($System.Util.CreateGUID(), "MSH:10")
        Do tHL7.SetValueAt("2.5", "MSH:12")

        // QRD - Query Definition
        Do tHL7.SetValueAt($ZDateTime($Horolog, 3, 1), "QRD:1")
        Do tHL7.SetValueAt("R", "QRD:2")        // Response type: Real-time
        Do tHL7.SetValueAt("I", "QRD:3")        // Query format: Immediate
        Do tHL7.SetValueAt(pRequest.PatientRUT, "QRD:8")
        Do tHL7.SetValueAt("DEM", "QRD:9")      // What: Demographics

        // Si es FULL_CONTEXT, pedir tambien historial
        If (pRequest.QueryType = "FULL_CONTEXT") {
            Do tHL7.SetValueAt("DEM,HIS,ALG,MED", "QRD:9")
        }

        // Enviar y esperar respuesta
        $$$LOGINFO("Enviando QRY^A19 a TrakCare para RUT: " _ pRequest.PatientRUT)
        Set tSC = ..Adapter.SendMessageSync(tHL7, .tResponseHL7, ..QueryTimeout)

        If $$$ISERR(tSC) {
            $$$LOGERROR("Error enviando query a TrakCare: " _ $System.Status.GetErrorText(tSC))
            Quit
        }

        // Parsear respuesta ADR
        If ($IsObject(tResponseHL7)) {
            Set tSC = ..ParseADRResponse(tResponseHL7, pResponse)
        } Else {
            $$$LOGWARNING("TrakCare no respondio dentro del timeout")
            Set tSC = $$$ERROR(5001, "TrakCare timeout")
        }

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Excepcion en TrakCareQuery: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Parsea la respuesta ADR de TrakCare y llena el objeto PatientData
Method ParseADRResponse(pHL7 As EnsLib.HL7.Message, pData As Triage.Msg.PatientData) As %Status
{
    Set tSC = $$$OK
    Try {
        // Datos demograficos del segmento PID
        Set pData.RUT = pHL7.GetValueAt("PID:3.1")
        Set pData.FirstName = pHL7.GetValueAt("PID:5.2")
        Set pData.LastName = pHL7.GetValueAt("PID:5.1")
        Set pData.DateOfBirth = pHL7.GetValueAt("PID:7")
        Set pData.Gender = pHL7.GetValueAt("PID:8")
        Set pData.Phone = pHL7.GetValueAt("PID:13")
        Set pData.Address = pHL7.GetValueAt("PID:11.1")

        // Siguiente de kin / contacto emergencia (NK1)
        Set pData.EmergencyContact = pHL7.GetValueAt("NK1:2.1") _ " " _ pHL7.GetValueAt("NK1:2.2")
        Set pData.EmergencyPhone = pHL7.GetValueAt("NK1:5")

        // Alergias del segmento AL1 (puede haber multiples)
        Set tAllergyCount = pHL7.GetValueAt("AL1(*)")
        Set pData.Allergies = ""
        For i = 1:1:tAllergyCount {
            Set tAllergy = pHL7.GetValueAt("AL1(" _ i _ "):3.2")
            If (tAllergy '= "") {
                Set pData.Allergies = pData.Allergies _ $Select(pData.Allergies '= "" : ", ", 1:"") _ tAllergy
            }
        }

        // Historial de visitas del segmento PV1
        Set pData.LastVisitDate = pHL7.GetValueAt("PV1:44")
        Set pData.AttendingDoctor = pHL7.GetValueAt("PV1:7.2") _ " " _ pHL7.GetValueAt("PV1:7.3")

        // Insurance (IN1)
        Set pData.InsuranceType = pHL7.GetValueAt("IN1:4")

        $$$LOGINFO("Datos del paciente obtenidos de TrakCare: " _ pData.RUT)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGWARNING("Error parseando ADR: " _ ex.DisplayString())
    }

    Quit tSC
}

}
