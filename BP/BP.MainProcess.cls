/// Business Process: Orquestador Principal del Triage
/// Coordina el flujo completo desde la deteccion de presencia hasta
/// el registro en TrakCare. Implementa decisiones, paralelismo,
/// compensaciones y validaciones de completitud.
Class Triage.BP.MainProcess Extends Ens.BusinessProcessBPL
{

/// Timeout global del proceso (segundos)
Property ProcessTimeout As %Integer [ InitialExpression = 300 ];

/// UUID de la sesion de triage actual
Property SessionUUID As %String;

/// RUT del paciente identificado
Property PatientRUT As %String;

/// Datos del paciente desde TrakCare
Property PatientContext As Triage.Msg.PatientData;

/// Signos vitales capturados
Property VitalSigns As Triage.Msg.VitalSignsResponse;

/// Resultado de la clasificacion ESI
Property Classification As Triage.Msg.ClassificationResult;

/// Timestamp de inicio para calculo de duracion
Property StartTimestamp As %String;

Storage Default
{
<Data name="MainProcessDefaultData">
<Subscript>"MainProcess"</Subscript>
<Value name="1">
<Value>ProcessTimeout</Value>
</Value>
<Value name="2">
<Value>SessionUUID</Value>
</Value>
<Value name="3">
<Value>PatientRUT</Value>
</Value>
<Value name="4">
<Value>PatientContext</Value>
</Value>
<Value name="5">
<Value>VitalSigns</Value>
</Value>
<Value name="6">
<Value>Classification</Value>
</Value>
<Value name="7">
<Value>StartTimestamp</Value>
</Value>
</Data>
<Type>%Storage.Persistent</Type>
}

/// Definicion BPL del flujo de triage
XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript' request='Triage.Msg.TriageStartRequest'
         response='Triage.Msg.TriageCompleteResponse' timeout='300'>

  <context>
    <property name='SessionUUID' type='%String' />
    <property name='PatientRUT' type='%String' />
    <property name='FaceScore' type='%Numeric' />
    <property name='IdentMethod' type='%String' />
    <property name='ESILevel' type='%Integer' />
    <property name='ESIConfidence' type='%Numeric' />
    <property name='RequiresNurse' type='%Boolean' initialexpression='0' />
    <property name='TrakCareACK' type='%Boolean' initialexpression='0' />
    <property name='RetryCount' type='%Integer' initialexpression='0' />
  </context>

  <sequence>

    <!-- ============================================================ -->
    <!-- FASE 1: INICIO Y REGISTRO DE SESION                          -->
    <!-- ============================================================ -->
    <code name='InitSession'>
      <![CDATA[
        // Generar UUID para la sesion
        Set context.SessionUUID = $System.Util.CreateGUID()
        Set ..SessionUUID = context.SessionUUID
        Set ..StartTimestamp = $ZDateTime($Horolog, 3, 1)

        // Registrar sesion en base de datos
        Set tSQL = "INSERT INTO Triage.Session (SessionUUID, KioscoID, Status, StartedAt) VALUES (?, ?, 'STARTED', CURRENT_TIMESTAMP)"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL, context.SessionUUID, request.KioscoID)

        $$$LOGINFO("Sesion iniciada: " _ context.SessionUUID)
      ]]>
    </code>

    <!-- ============================================================ -->
    <!-- FASE 2: IDENTIFICACION DEL PACIENTE                          -->
    <!-- ============================================================ -->
    <scope>
      <faulthandlers>
        <catchall>
          <code name='IdentFallback'>
            <![CDATA[
              // Si falla la identificacion facial, activar modo manual
              Set context.IdentMethod = "MANUAL"
              $$$LOGWARNING("Identificacion facial fallida. Modo manual activado.")
            ]]>
          </code>
          <call name='RequestManualIdent' target='Triage.BO.NurseAlertStation'
                async='0' timeout='120'>
            <request type='Triage.Msg.ManualIdentRequest'>
              <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
              <assign property='callrequest.Reason' value='"FACE_VERIFY_FAILED"' />
            </request>
            <response type='Triage.Msg.ManualIdentResponse'>
              <assign property='context.PatientRUT' value='callresponse.PatientRUT' />
              <assign property='context.IdentMethod' value='"MANUAL"' />
            </response>
          </call>
        </catchall>
      </faulthandlers>

      <!-- Verificacion facial -->
      <if name='HasFrame' condition='request.HasFrame = 1'>
        <true>
          <call name='VerifyFace' target='Triage.BO.FaceVerification' async='0' timeout='10'>
            <request type='Triage.Msg.FaceVerifyRequest'>
              <assign property='callrequest.FrameData' value='request.FrameData' />
              <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
            </request>
            <response type='Triage.Msg.FaceVerifyResponse'>
              <assign property='context.FaceScore' value='callresponse.SimilarityScore' />
              <assign property='context.PatientRUT' value='callresponse.MatchedRUT' />
              <assign property='context.IdentMethod' value='callresponse.Method' />
            </response>
          </call>

          <!-- Decision: Verificar resultado facial -->
          <if name='CheckFaceScore' condition='context.FaceScore &lt; 0.85'>
            <true>
              <!-- Score insuficiente: solicitar confirmacion -->
              <call name='RequestConfirm' target='Triage.BO.NurseAlertStation'
                    async='0' timeout='120'>
                <request type='Triage.Msg.ManualIdentRequest'>
                  <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
                  <assign property='callrequest.Reason' value='"LOW_FACE_SCORE"' />
                  <assign property='callrequest.SuggestedRUT' value='context.PatientRUT' />
                </request>
                <response type='Triage.Msg.ManualIdentResponse'>
                  <assign property='context.PatientRUT' value='callresponse.PatientRUT' />
                  <assign property='context.IdentMethod' value='"FACE_CONFIRM"' />
                </response>
              </call>
            </true>
            <false>
              <code name='AutoVerified'>
                <![CDATA[
                  Set context.IdentMethod = "FACE_AUTO"
                  $$$LOGINFO("Paciente verificado automaticamente. RUT: " _ context.PatientRUT _ " Score: " _ context.FaceScore)
                ]]>
              </code>
            </false>
          </if>
        </true>
        <false>
          <!-- Sin frame: solicitar identificacion manual -->
          <call name='ManualIdentNoFrame' target='Triage.BO.NurseAlertStation'
                async='0' timeout='120'>
            <request type='Triage.Msg.ManualIdentRequest'>
              <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
              <assign property='callrequest.Reason' value='"NO_FRAME"' />
            </request>
            <response type='Triage.Msg.ManualIdentResponse'>
              <assign property='context.PatientRUT' value='callresponse.PatientRUT' />
              <assign property='context.IdentMethod' value='"MANUAL"' />
            </response>
          </call>
        </false>
      </if>
    </scope>

    <!-- Actualizar sesion con datos de identificacion -->
    <code name='UpdateSessionIdent'>
      <![CDATA[
        Set ..PatientRUT = context.PatientRUT
        Set tSQL = "UPDATE Triage.Session SET PatientRUT=?, IdentMethod=?, FaceScore=?, IdentifiedAt=CURRENT_TIMESTAMP, Status='IDENTIFIED' WHERE SessionUUID=?"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL, context.PatientRUT, context.IdentMethod, context.FaceScore, context.SessionUUID)
      ]]>
    </code>

    <!-- ============================================================ -->
    <!-- FASE 3: CONSULTA DE DATOS EN TRAKCARE (paralelo con vitals)  -->
    <!-- ============================================================ -->
    <fork>
      <!-- Rama 1: Obtener contexto del paciente de TrakCare -->
      <branch name='TrakCareQuery'>
        <call name='QueryTrakCare' target='Triage.BO.TrakCareQuery' async='0' timeout='15'>
          <request type='Triage.Msg.TrakCareQueryRequest'>
            <assign property='callrequest.PatientRUT' value='context.PatientRUT' />
            <assign property='callrequest.QueryType' value='"FULL_CONTEXT"' />
          </request>
          <response type='Triage.Msg.PatientData'>
            <assign property='context.PatientContext' value='callresponse' />
          </response>
        </call>
      </branch>

      <!-- Rama 2: Captura de signos vitales (paralelo) -->
      <branch name='VitalsCapture'>
        <call name='CaptureVitals' target='Triage.BO.VitalSignsCollector' async='0' timeout='60'>
          <request type='Triage.Msg.VitalsRequest'>
            <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
            <assign property='callrequest.KioscoID' value='request.KioscoID' />
          </request>
          <response type='Triage.Msg.VitalSignsResponse'>
            <assign property='context.VitalSigns' value='callresponse' />
          </response>
        </call>
      </branch>
    </fork>

    <!-- ============================================================ -->
    <!-- FASE 4: CUESTIONARIO LLM + CLASIFICACION ESI                 -->
    <!-- ============================================================ -->
    <call name='LLMConversation' target='Triage.BO.LLMConversation' async='0' timeout='120'>
      <request type='Triage.Msg.LLMRequest'>
        <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
        <assign property='callrequest.PatientRUT' value='context.PatientRUT' />
        <assign property='callrequest.PatientContext' value='context.PatientContext' />
        <assign property='callrequest.VitalSigns' value='context.VitalSigns' />
      </request>
      <response type='Triage.Msg.LLMResponse'>
        <assign property='context.SymptomsStructured' value='callresponse.StructuredSymptoms' />
      </response>
    </call>

    <!-- Clasificacion ESI -->
    <call name='ClassifyESI' target='Triage.BO.ESIClassifier' async='0' timeout='10'>
      <request type='Triage.Msg.ClassifyRequest'>
        <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
        <assign property='callrequest.VitalSigns' value='context.VitalSigns' />
        <assign property='callrequest.Symptoms' value='context.SymptomsStructured' />
        <assign property='callrequest.PatientContext' value='context.PatientContext' />
      </request>
      <response type='Triage.Msg.ClassificationResult'>
        <assign property='context.ESILevel' value='callresponse.PredictedESI' />
        <assign property='context.ESIConfidence' value='callresponse.Confidence' />
        <assign property='context.Classification' value='callresponse' />
      </response>
    </call>

    <!-- ============================================================ -->
    <!-- FASE 5: DECISION DE ENRUTAMIENTO POR NIVEL ESI               -->
    <!-- ============================================================ -->
    <if name='CheckESICritical' condition='(context.ESILevel = 1) || (context.ESILevel = 2)'>
      <true>
        <!-- ESI 1-2: SIEMPRE requiere confirmacion de enfermera -->
        <code name='SetRequiresNurse'>
          <![CDATA[
            Set context.RequiresNurse = 1
            $$$LOGINFO("ESI " _ context.ESILevel _ " - Requiere confirmacion de enfermera")
          ]]>
        </code>
        <call name='NurseConfirmation' target='Triage.BO.NurseAlertStation'
              async='0' timeout='300'>
          <request type='Triage.Msg.NurseConfirmRequest'>
            <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
            <assign property='callrequest.ESILevel' value='context.ESILevel' />
            <assign property='callrequest.Confidence' value='context.ESIConfidence' />
            <assign property='callrequest.Urgency' value='"CRITICAL"' />
          </request>
          <response type='Triage.Msg.NurseConfirmResponse'>
            <assign property='context.ESILevel' value='callresponse.ConfirmedESI' />
          </response>
        </call>
      </true>
      <false>
        <!-- ESI 3-5: Verificar confianza del modelo -->
        <if name='CheckConfidence' condition='context.ESIConfidence &lt; 0.90'>
          <true>
            <!-- Confianza baja: enviar a cola de revision -->
            <call name='NurseReview' target='Triage.BO.NurseAlertStation'
                  async='1'>
              <request type='Triage.Msg.NurseReviewRequest'>
                <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
                <assign property='callrequest.ESILevel' value='context.ESILevel' />
                <assign property='callrequest.Confidence' value='context.ESIConfidence' />
              </request>
            </call>
          </true>
        </if>
      </false>
    </if>

    <!-- ============================================================ -->
    <!-- FASE 6: REGISTRO EN TRAKCARE                                 -->
    <!-- ============================================================ -->
    <scope>
      <faulthandlers>
        <catchall>
          <!-- Si TrakCare falla, almacenar localmente -->
          <code name='LocalStorage'>
            <![CDATA[
              $$$LOGWARNING("TrakCare no disponible. Almacenando localmente.")
              Set tSQL = "UPDATE Triage.Session SET Status='LOCAL_STORED', TrakCareACK=0 WHERE SessionUUID=?"
              Do ##class(%SQL.Statement).%ExecDirect(, tSQL, context.SessionUUID)
              // Generar alerta
              Do ##class(Triage.Util.AlertManager).SendAlert("TRAKCARE_DOWN", "HIGH", "TrakCare no responde. Sesion " _ context.SessionUUID _ " almacenada localmente.")
            ]]>
          </code>
        </catchall>
      </faulthandlers>

      <call name='WriteTrakCare' target='Triage.BO.TrakCareWriter' async='0' timeout='15'>
        <request type='Triage.Msg.TrakCareWriteRequest'>
          <assign property='callrequest.SessionUUID' value='context.SessionUUID' />
          <assign property='callrequest.PatientRUT' value='context.PatientRUT' />
          <assign property='callrequest.ESILevel' value='context.ESILevel' />
          <assign property='callrequest.Classification' value='context.Classification' />
        </request>
        <response type='Triage.Msg.TrakCareWriteResponse'>
          <assign property='context.TrakCareACK' value='callresponse.ACK' />
        </response>
      </call>
    </scope>

    <!-- ============================================================ -->
    <!-- FASE 7: FINALIZACION Y METRICAS                              -->
    <!-- ============================================================ -->
    <code name='FinalizeSession'>
      <![CDATA[
        // Actualizar sesion como completada
        Set tSQL = "UPDATE Triage.Session SET Status='COMPLETED', ESILevel=?, ESIConfidence=?, CompletedAt=CURRENT_TIMESTAMP, TrakCareACK=? WHERE SessionUUID=?"
        Do ##class(%SQL.Statement).%ExecDirect(, tSQL, context.ESILevel, context.ESIConfidence, context.TrakCareACK, context.SessionUUID)

        // Registrar metricas
        Do ##class(Triage.Util.MetricsWriter).RecordSessionMetrics(context.SessionUUID)

        $$$LOGINFO("Triage completado. Sesion: " _ context.SessionUUID _ " ESI: " _ context.ESILevel)
      ]]>
    </code>

    <!-- Preparar respuesta -->
    <assign property='response.SessionUUID' value='context.SessionUUID' />
    <assign property='response.ESILevel' value='context.ESILevel' />
    <assign property='response.Status' value='"COMPLETED"' />

  </sequence>
</process>
}

}
