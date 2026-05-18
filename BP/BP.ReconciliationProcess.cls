/// Business Process: Reconciliacion con TrakCare
/// Se ejecuta periodicamente para sincronizar registros que fueron
/// almacenados localmente cuando TrakCare no estaba disponible.
/// Tambien detecta inconsistencias entre el sistema local e IRIS.
Class Triage.BP.ReconciliationProcess Extends Ens.BusinessProcessBPL
{

/// Intervalo entre ejecuciones de reconciliacion (segundos)
Property ReconciliationInterval As %Integer [ InitialExpression = 60 ];

/// Maximo de registros a reconciliar por ejecucion
Property BatchSize As %Integer [ InitialExpression = 20 ];

XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript' request='Triage.Msg.ReconciliationRequest'
         response='Triage.Msg.ReconciliationResponse'>

  <context>
    <property name='PendingCount' type='%Integer' initialexpression='0' />
    <property name='ReconciledCount' type='%Integer' initialexpression='0' />
    <property name='FailedCount' type='%Integer' initialexpression='0' />
  </context>

  <sequence>

    <!-- Buscar sesiones almacenadas localmente (TrakCare estaba caido) -->
    <code name='FindPending'>
      <![CDATA[
        Set tSQL = "SELECT SessionUUID, PatientRUT, ESILevel "
                 _ "FROM Triage.Session WHERE Status = 'LOCAL_STORED' "
                 _ "AND TrakCareACK = 0 "
                 _ "ORDER BY StartedAt ASC "
                 _ "FETCH FIRST " _ ..BatchSize _ " ROWS ONLY"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL)

        // Almacenar lista de pendientes
        Set ..PendingSessions = ##class(%ListOfDataTypes).%New()
        While tRS.%Next() {
            Do ..PendingSessions.Insert(tRS.%Get("SessionUUID"))
            Set context.PendingCount = context.PendingCount + 1
        }

        $$$LOGINFO("Reconciliacion: " _ context.PendingCount _ " sesiones pendientes")
      ]]>
    </code>

    <!-- Procesar cada sesion pendiente -->
    <if name='HasPending' condition='context.PendingCount > 0'>
      <true>
        <code name='ProcessPending'>
          <![CDATA[
            For i = 1:1:..PendingSessions.Count() {
                Set tSessionUUID = ..PendingSessions.GetAt(i)

                Try {
                    // Intentar escribir en TrakCare
                    Set tRequest = ##class(Triage.Msg.TrakCareWriteRequest).%New()
                    Set tRequest.SessionUUID = tSessionUUID
                    Set tRequest.IsReconciliation = 1

                    // Obtener datos de la sesion
                    Set tSQL = "SELECT PatientRUT, ESILevel FROM Triage.Session WHERE SessionUUID = ?"
                    Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, tSessionUUID)
                    If tRS.%Next() {
                        Set tRequest.PatientRUT = tRS.%Get("PatientRUT")
                        Set tRequest.ESILevel = tRS.%Get("ESILevel")
                    }

                    // Enviar a TrakCare (sincrono para controlar resultado)
                    Set tSC = ..SendRequestSync("Triage.BO.TrakCareWriter", tRequest, .tResponse, 10)

                    If $$$ISOK(tSC) && tResponse.ACK {
                        // Exito: actualizar estado
                        Set tSQL = "UPDATE Triage.Session SET Status='COMPLETED', TrakCareACK=1, CompletedAt=CURRENT_TIMESTAMP WHERE SessionUUID=?"
                        Do ##class(%SQL.Statement).%ExecDirect(, tSQL, tSessionUUID)
                        Set context.ReconciledCount = context.ReconciledCount + 1
                    } Else {
                        Set context.FailedCount = context.FailedCount + 1
                    }
                } Catch ex {
                    Set context.FailedCount = context.FailedCount + 1
                    $$$LOGWARNING("Reconciliacion fallida para " _ tSessionUUID _ ": " _ ex.DisplayString())
                }
            }

            $$$LOGINFO("Reconciliacion completada: " _ context.ReconciledCount _ " exitosas, " _ context.FailedCount _ " fallidas")
          ]]>
        </code>
      </true>
    </if>

    <!-- Respuesta -->
    <assign property='response.PendingCount' value='context.PendingCount' />
    <assign property='response.ReconciledCount' value='context.ReconciledCount' />
    <assign property='response.FailedCount' value='context.FailedCount' />

  </sequence>
</process>
}

/// Lista de sesiones pendientes (propiedad interna)
Property PendingSessions As %ListOfDataTypes [ Private ];

}
