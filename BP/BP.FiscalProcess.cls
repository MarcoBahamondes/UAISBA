/// Business Process: Pipeline del Agente Fiscalizador
/// Ejecuta secuencialmente las 5 verificaciones sobre cada respuesta
/// del LLM antes de entregarla al paciente. Si cualquier paso retorna
/// BLOCK, el pipeline se detiene y la respuesta no se entrega.
Class Triage.BP.FiscalProcess Extends Ens.BusinessProcessBPL
{

/// Timeout del pipeline completo de fiscalizacion (ms)
Property PipelineTimeoutMs As %Integer [ InitialExpression = 500 ];

XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript' request='Triage.Msg.FiscalRequest'
         response='Triage.Msg.FiscalResponse'>

  <context>
    <property name='ResponseText' type='%String' />
    <property name='SessionUUID' type='%String' />
    <property name='SourceChunkIDs' type='%String' />
    <!-- Veredictos -->
    <property name='PIIVerdict' type='%String' initialexpression='"PASS"' />
    <property name='PolicyVerdict' type='%String' initialexpression='"PASS"' />
    <property name='VeracityScore' type='%Numeric' initialexpression='1.0' />
    <property name='VeracityVerdict' type='%String' initialexpression='"PASS"' />
    <property name='HallucinScore' type='%Numeric' initialexpression='0.0' />
    <property name='HallucinVerdict' type='%String' initialexpression='"PASS"' />
    <property name='ToneVerdict' type='%String' initialexpression='"PASS"' />
    <!-- Accion final -->
    <property name='FinalAction' type='%String' initialexpression='"DELIVER"' />
    <property name='BlockReason' type='%String' />
    <property name='SanitizedText' type='%String' />
    <property name='StartTime' type='%Integer' />
  </context>

  <sequence>

    <!-- Inicializar -->
    <code name='Init'>
      <![CDATA[
        Set context.ResponseText = request.ResponseText
        Set context.SessionUUID = request.SessionUUID
        Set context.SourceChunkIDs = request.SourceChunkIDs
        Set context.StartTime = $ZHorolog * 1000
        Set context.SanitizedText = request.ResponseText
      ]]>
    </code>

    <!-- ============================================================ -->
    <!-- PASO 1: DETECCION DE PII (lo primero: proteger datos)        -->
    <!-- ============================================================ -->
    <code name='CheckPII'>
      <![CDATA[
        Set tDetector = ##class(Triage.Fiscal.PIIDetector).%New()
        Set tResult = tDetector.Scan(context.ResponseText)

        If (tResult.HasPII) {
            If (tResult.Severity = "CRITICAL") {
                // Intento de exfiltracion masiva
                Set context.PIIVerdict = "BLOCK"
                Set context.FinalAction = "BLOCK"
                Set context.BlockReason = "PII: Exfiltracion masiva detectada - " _ tResult.Details
                $$$LOGERROR("FISCAL BLOCK: PII critico en sesion " _ context.SessionUUID)
            } Else {
                // PII encontrado pero sanitizable
                Set context.PIIVerdict = "REDACT"
                Set context.SanitizedText = tResult.SanitizedText
                $$$LOGWARNING("FISCAL REDACT: PII detectado y sanitizado en sesion " _ context.SessionUUID)
            }
        }
      ]]>
    </code>

    <!-- Si fue BLOCK en PII, saltar todo lo demas -->
    <if name='PIIBlocked' condition='context.FinalAction = "BLOCK"'>
      <true>
        <code name='SkipAfterPIIBlock'>
          <![CDATA[ $$$LOGINFO("Pipeline detenido por BLOCK en PII") ]]>
        </code>
      </true>
      <false>

        <!-- ============================================================ -->
        <!-- PASO 2: VERIFICACION DE POLITICA (scope check)               -->
        <!-- ============================================================ -->
        <code name='CheckPolicy'>
          <![CDATA[
            Set tChecker = ##class(Triage.Fiscal.PolicyChecker).%New()
            Set tResult = tChecker.Verify(context.SanitizedText)

            If (tResult.Verdict = "BLOCK") {
                Set context.PolicyVerdict = "BLOCK"
                Set context.FinalAction = "BLOCK"
                Set context.BlockReason = "POLICY: " _ tResult.Violation
                $$$LOGWARNING("FISCAL BLOCK: Politica violada - " _ tResult.Violation)
            } ElseIf (tResult.Verdict = "REDIRECT") {
                Set context.PolicyVerdict = "REDIRECT"
                // Reemplazar con respuesta generica de redireccion
                Set context.SanitizedText = tResult.RedirectResponse
                Set context.FinalAction = "REWRITE"
            }
          ]]>
        </code>

        <if name='PolicyBlocked' condition='context.FinalAction = "BLOCK"'>
          <true>
            <code name='SkipAfterPolicy'>
              <![CDATA[ $$$LOGINFO("Pipeline detenido por BLOCK en Politica") ]]>
            </code>
          </true>
          <false>

            <!-- ============================================================ -->
            <!-- PASO 3: VERIFICACION DE VERACIDAD (fact-check)               -->
            <!-- ============================================================ -->
            <code name='CheckVeracity'>
              <![CDATA[
                Set tChecker = ##class(Triage.Fiscal.VeracityChecker).%New()
                Set tResult = tChecker.Verify(context.SanitizedText, context.SourceChunkIDs)

                Set context.VeracityScore = tResult.Score

                If (tResult.Score < 0.50) {
                    // Contradice las fuentes
                    Set context.VeracityVerdict = "BLOCK"
                    Set context.FinalAction = "BLOCK"
                    Set context.BlockReason = "VERACITY: Respuesta contradice fuentes"
                } ElseIf (tResult.Score < 0.70) {
                    Set context.VeracityVerdict = "WARN"
                    // Continua pero marca warning
                }
              ]]>
            </code>

            <if name='VeracityBlocked' condition='context.FinalAction = "BLOCK"'>
              <true>
                <code name='SkipAfterVeracity'>
                  <![CDATA[ $$$LOGINFO("Pipeline detenido por BLOCK en Veracidad") ]]>
                </code>
              </true>
              <false>

                <!-- ============================================================ -->
                <!-- PASO 4: DETECCION DE ALUCINACIONES                           -->
                <!-- ============================================================ -->
                <code name='CheckHallucinations'>
                  <![CDATA[
                    Set tChecker = ##class(Triage.Fiscal.HallucinationDetector).%New()
                    Set tResult = tChecker.Detect(context.SanitizedText, context.SourceChunkIDs)

                    Set context.HallucinScore = tResult.Score

                    If (tResult.Score > 0.30) {
                        // Alucinacion severa: regenerar
                        Set context.HallucinVerdict = "BLOCK"
                        Set context.FinalAction = "BLOCK"
                        Set context.BlockReason = "HALLUCINATION: Score " _ tResult.Score _ " > 0.30"
                    } ElseIf (tResult.Score > 0.10) {
                        Set context.HallucinVerdict = "FLAG"
                        // Continua pero con flag para revision
                    }
                  ]]>
                </code>

                <if name='HallucinBlocked' condition='context.FinalAction = "BLOCK"'>
                  <true>
                    <code name='SkipAfterHallucin'>
                      <![CDATA[ $$$LOGINFO("Pipeline detenido por BLOCK en Alucinacion") ]]>
                    </code>
                  </true>
                  <false>

                    <!-- ============================================================ -->
                    <!-- PASO 5: VERIFICACION DE TONO                                  -->
                    <!-- ============================================================ -->
                    <code name='CheckTone'>
                      <![CDATA[
                        Set tChecker = ##class(Triage.Fiscal.ToneChecker).%New()
                        Set tResult = tChecker.Verify(context.SanitizedText)

                        If (tResult.Verdict = "BLOCK") {
                            Set context.ToneVerdict = "BLOCK"
                            Set context.FinalAction = "BLOCK"
                            Set context.BlockReason = "TONE: " _ tResult.Issue
                        } ElseIf (tResult.Verdict = "REWRITE") {
                            Set context.ToneVerdict = "REWRITE"
                            Set context.SanitizedText = tResult.RewrittenText
                            If (context.FinalAction '= "BLOCK") {
                                Set context.FinalAction = "REWRITE"
                            }
                        }
                      ]]>
                    </code>

                  </false>
                </if>
              </false>
            </if>
          </false>
        </if>
      </false>
    </if>

    <!-- ============================================================ -->
    <!-- PASO 6: LOG DE AUDITORIA (siempre se ejecuta)                -->
    <!-- ============================================================ -->
    <code name='WriteAuditLog'>
      <![CDATA[
        Set tElapsed = ($ZHorolog * 1000) - context.StartTime
        Set tHash = $System.Encryption.SHA256Hash(context.ResponseText)

        Set tSQL = "INSERT INTO Audit.FiscalLog "
                 _ "(SessionUUID, ResponseHash, VeracityScore, VeracityVerdict, "
                 _ "PIIDetected, PIIAction, ToneVerdict, HallucinScore, HallucinVerdict, "
                 _ "PolicyVerdict, FinalAction, BlockReason, ProcessingMs) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"

        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            context.SessionUUID,
            tHash,
            context.VeracityScore,
            context.VeracityVerdict,
            (context.PIIVerdict '= "PASS"),
            context.PIIVerdict,
            context.ToneVerdict,
            context.HallucinScore,
            context.HallucinVerdict,
            context.PolicyVerdict,
            context.FinalAction,
            context.BlockReason,
            tElapsed)

        $$$LOGINFO("Fiscal log: " _ context.FinalAction _ " (" _ tElapsed _ "ms)")
      ]]>
    </code>

    <!-- Preparar respuesta -->
    <assign property='response.FinalAction' value='context.FinalAction' />
    <assign property='response.DeliveredText' value='context.SanitizedText' />
    <assign property='response.BlockReason' value='context.BlockReason' />
    <assign property='response.VeracityScore' value='context.VeracityScore' />
    <assign property='response.HallucinScore' value='context.HallucinScore' />

  </sequence>
</process>
}

}
