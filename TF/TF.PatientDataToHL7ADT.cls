/// Data Transformation: PatientData + Classification -> HL7 ADT^A04
/// Transforma los datos internos del triage completado a un mensaje
/// HL7 ADT^A04 (registro de paciente ambulatorio) para enviar a TrakCare.
Class Triage.TF.PatientDataToHL7ADT Extends Ens.DataTransformDTL [ DependsOn = (Triage.Msg.TrakCareWriteRequest, EnsLib.HL7.Message) ]
{

Parameter IGNOREMISSINGSOURCE = 1;
Parameter REPORTERRORS = 1;

XData DTL [ XMLNamespace = "http://www.intersystems.com/dtl" ]
{
<transform sourceClass='Triage.Msg.TrakCareWriteRequest' targetClass='EnsLib.HL7.Message'
           targetDocType='2.5:ADT_A04' create='new' language='objectscript'>

  <!-- MSH: Message Header -->
  <assign value='"TRIAGE_IRIS"' property='target.{MSH:3}' action='set' />
  <assign value='"TRIAGE"' property='target.{MSH:4}' action='set' />
  <assign value='"TRAKCARE"' property='target.{MSH:5}' action='set' />
  <assign value='"HOSPITAL"' property='target.{MSH:6}' action='set' />
  <assign value='$ZDateTime($Horolog, 3, 1)' property='target.{MSH:7}' action='set' />
  <assign value='"ADT^A04"' property='target.{MSH:9}' action='set' />
  <assign value='source.SessionUUID' property='target.{MSH:10}' action='set' />
  <assign value='"P"' property='target.{MSH:11}' action='set' />
  <assign value='"2.5"' property='target.{MSH:12}' action='set' />

  <!-- EVN: Event Type -->
  <assign value='"A04"' property='target.{EVN:1}' action='set' />
  <assign value='$ZDateTime($Horolog, 3, 1)' property='target.{EVN:2}' action='set' />
  <assign value='"TRIAGE_SYSTEM"' property='target.{EVN:5}' action='set' />

  <!-- PID: Patient Identification -->
  <assign value='source.PatientRUT' property='target.{PID:3.1}' action='set' />
  <assign value='"RUT"' property='target.{PID:3.5}' action='set' />

  <!-- PV1: Patient Visit -->
  <assign value='"E"' property='target.{PV1:2}' action='set' />
  <assign value='"ER^TRIAGE"' property='target.{PV1:3}' action='set' />
  <assign value='"E"' property='target.{PV1:4}' action='set' />
  <assign value='source.ESILevel' property='target.{PV1:18}' action='set' />
  <assign value='$ZDateTime($Horolog, 3, 1)' property='target.{PV1:44}' action='set' />

  <!-- DG1: Diagnosis / ESI Classification -->
  <assign value='"ESI-"_source.ESILevel' property='target.{DG1:3.1}' action='set' />
  <assign value='"Emergency Severity Index Level "_source.ESILevel' property='target.{DG1:3.2}' action='set' />
  <assign value='"ESI"' property='target.{DG1:3.3}' action='set' />
  <assign value='"AI_TRIAGE"' property='target.{DG1:6}' action='set' />

  <!-- OBX: Observations (AI Confidence + Model Version) -->
  <code>
    <![CDATA[
      If $IsObject(source.Classification) {
          // OBX-1: AI Confidence Score
          Do target.SetValueAt("1", "OBX(1):1")
          Do target.SetValueAt("NM", "OBX(1):2")
          Do target.SetValueAt("AI_CONFIDENCE^AI Model Confidence^LOCAL", "OBX(1):3")
          Do target.SetValueAt(source.Classification.Confidence * 100, "OBX(1):5")
          Do target.SetValueAt("%", "OBX(1):6")
          Do target.SetValueAt("F", "OBX(1):11")

          // OBX-2: Model Version
          Do target.SetValueAt("2", "OBX(2):1")
          Do target.SetValueAt("ST", "OBX(2):2")
          Do target.SetValueAt("MODEL_VERSION^AI Model Version^LOCAL", "OBX(2):3")
          Do target.SetValueAt(source.Classification.ModelVersion, "OBX(2):5")
          Do target.SetValueAt("F", "OBX(2):11")

          // OBX-3: Top SHAP Feature (explicabilidad)
          If (source.Classification.TopFeature1 '= "") {
              Do target.SetValueAt("3", "OBX(3):1")
              Do target.SetValueAt("ST", "OBX(3):2")
              Do target.SetValueAt("SHAP_TOP^Top Contributing Factor^LOCAL", "OBX(3):3")
              Do target.SetValueAt(source.Classification.TopFeature1 _ " (" _ source.Classification.TopFeature1SHAP _ ")", "OBX(3):5")
              Do target.SetValueAt("F", "OBX(3):11")
          }
      }
    ]]>
  </code>

  <!-- ZTR: Segmento Custom para metadata de triage (Z-segment) -->
  <code>
    <![CDATA[
      // Segmento Z custom para datos especificos del triage AI
      Do target.SetValueAt(source.SessionUUID, "ZTR:1")
      Do target.SetValueAt("AI_TRIAGE_V2", "ZTR:2")
      Do target.SetValueAt($ZDateTime($Horolog, 3, 1), "ZTR:3")
    ]]>
  </code>

</transform>
}

}
