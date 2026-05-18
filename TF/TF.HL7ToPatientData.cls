/// Data Transformation: HL7 ADR -> PatientData
/// Transforma un mensaje HL7 ADR (respuesta a query de paciente)
/// al objeto interno Triage.Msg.PatientData usado por el orquestador.
Class Triage.TF.HL7ToPatientData Extends Ens.DataTransformDTL [ DependsOn = (EnsLib.HL7.Message, Triage.Msg.PatientData) ]
{

Parameter IGNOREMISSINGSOURCE = 1;
Parameter REPORTERRORS = 1;

XData DTL [ XMLNamespace = "http://www.intersystems.com/dtl" ]
{
<transform sourceClass='EnsLib.HL7.Message' targetClass='Triage.Msg.PatientData'
           sourceDocType='2.5:ADR_A19' create='new' language='objectscript'>

  <!-- PID: Patient Identification -->
  <assign value='source.{PID:3.1}' property='target.RUT' action='set' />
  <assign value='source.{PID:5.1}' property='target.LastName' action='set' />
  <assign value='source.{PID:5.2}' property='target.FirstName' action='set' />
  <assign value='source.{PID:7}' property='target.DateOfBirth' action='set' />
  <assign value='source.{PID:8}' property='target.Gender' action='set' />
  <assign value='source.{PID:13.1}' property='target.Phone' action='set' />
  <assign value='source.{PID:11.1}' property='target.Address' action='set' />

  <!-- NK1: Emergency Contact -->
  <assign value='source.{NK1:2.2}_" "_source.{NK1:2.1}' property='target.EmergencyContact' action='set' />
  <assign value='source.{NK1:5}' property='target.EmergencyPhone' action='set' />

  <!-- PV1: Patient Visit (ultima visita) -->
  <assign value='source.{PV1:44}' property='target.LastVisitDate' action='set' />
  <assign value='source.{PV1:7.2}_" "_source.{PV1:7.3}' property='target.AttendingDoctor' action='set' />

  <!-- IN1: Insurance -->
  <assign value='source.{IN1:4}' property='target.InsuranceType' action='set' />

  <!-- AL1: Allergies (concatenar multiples) -->
  <code>
    <![CDATA[
      Set tAllergies = ""
      Set tCount = source.GetValueAt("AL1(*)")
      For i = 1:1:tCount {
          Set tAllergen = source.GetValueAt("AL1(" _ i _ "):3.2")
          If (tAllergen '= "") {
              Set tAllergies = tAllergies _ $Select(tAllergies '= "": ", ", 1:"") _ tAllergen
          }
      }
      Set target.Allergies = tAllergies
    ]]>
  </code>

  <!-- DG1: Diagnosticos previos -->
  <code>
    <![CDATA[
      Set tDiagnoses = ""
      Set tCount = source.GetValueAt("DG1(*)")
      For i = 1:1:tCount {
          Set tDiag = source.GetValueAt("DG1(" _ i _ "):3.2")
          If (tDiag '= "") {
              Set tDiagnoses = tDiagnoses _ $Select(tDiagnoses '= "": "; ", 1:"") _ tDiag
          }
      }
      Set target.PreviousDiagnoses = tDiagnoses
    ]]>
  </code>

  <!-- Calcular flags derivados -->
  <code>
    <![CDATA[
      // Determinar si es paciente frecuente (>3 visitas en 6 meses)
      Set tVisitCount = source.GetValueAt("PV1:44.2")
      Set target.IsFrequent = (tVisitCount > 3)

      // Calcular edad
      Set tDOB = target.DateOfBirth
      Try {
          Set tAge = ($Horolog - $ZDateH(tDOB, 3)) \ 365
          Set target.Age = tAge
      } Catch {
          Set target.Age = 0
      }
    ]]>
  </code>

</transform>
}

}
