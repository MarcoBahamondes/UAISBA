/// Business Process: Sincronizacion de Datos del Paciente
/// Procesa actualizaciones de datos demograficos recibidas desde TrakCare
/// via HL7 y actualiza la tabla local Patient.Demographics.
/// Tambien actualiza embeddings faciales si hay nueva foto disponible.
Class Triage.BP.PatientSync Extends Ens.BusinessProcessBPL
{

/// Timeout del proceso de sincronizacion
Property SyncTimeout As %Integer [ InitialExpression = 30 ];

XData BPL [ XMLNamespace = "http://www.intersystems.com/bpl" ]
{
<process language='objectscript' request='Triage.Msg.PatientUpdateRequest'
         response='Triage.Msg.PatientSyncResponse'>

  <context>
    <property name='PatientExists' type='%Boolean' initialexpression='0' />
    <property name='RUT' type='%String' />
    <property name='NeedsEmbeddingUpdate' type='%Boolean' initialexpression='0' />
  </context>

  <sequence>

    <!-- Verificar si el paciente ya existe localmente -->
    <code name='CheckExistence'>
      <![CDATA[
        Set context.RUT = request.RUT
        Set tSQL = "SELECT COUNT(*) AS Cnt FROM Patient.Demographics WHERE RUT = ?"
        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL, context.RUT)
        If tRS.%Next() {
            Set context.PatientExists = (tRS.%Get("Cnt") > 0)
        }
      ]]>
    </code>

    <if name='PatientExists' condition='context.PatientExists = 1'>
      <true>
        <!-- Actualizar datos existentes -->
        <code name='UpdatePatient'>
          <![CDATA[
            Set tSQL = "UPDATE Patient.Demographics SET "
                     _ "FirstName=?, LastName=?, DateOfBirth=?, Gender=?, "
                     _ "UpdatedAt=CURRENT_TIMESTAMP "
                     _ "WHERE RUT=?"
            Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
                request.FirstName, request.LastName,
                request.DateOfBirth, request.Gender, context.RUT)

            $$$LOGINFO("Paciente actualizado: " _ context.RUT)

            // Registrar cambio en audit
            Do ##class(Triage.Util.AuditWriter).LogDataChange(
                "Patient.Demographics", context.RUT, "UPDATE",
                "SYSTEM_HL7", "", "")
          ]]>
        </code>
      </true>
      <false>
        <!-- Insertar nuevo paciente -->
        <code name='InsertPatient'>
          <![CDATA[
            Set tSQL = "INSERT INTO Patient.Demographics "
                     _ "(RUT, FirstName, LastName, DateOfBirth, Gender, TrakCareID) "
                     _ "VALUES (?, ?, ?, ?, ?, ?)"
            Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
                context.RUT, request.FirstName, request.LastName,
                request.DateOfBirth, request.Gender, request.TrakCareID)

            $$$LOGINFO("Nuevo paciente registrado: " _ context.RUT)
            Set context.NeedsEmbeddingUpdate = 1
          ]]>
        </code>
      </false>
    </if>

    <!-- Si es paciente nuevo y tiene foto, generar embedding facial -->
    <if name='NeedsEmbedding' condition='context.NeedsEmbeddingUpdate = 1'>
      <true>
        <call name='GenerateFaceEmbedding' target='Triage.BO.FaceVerification'
              async='1'>
          <request type='Triage.Msg.FaceEmbedRequest'>
            <assign property='callrequest.PatientRUT' value='context.RUT' />
            <assign property='callrequest.Source' value='"carnet"' />
          </request>
        </call>
      </true>
    </if>

    <!-- Respuesta -->
    <assign property='response.Status' value='"SYNCED"' />
    <assign property='response.PatientRUT' value='context.RUT' />
    <assign property='response.WasNew' value='(context.PatientExists = 0)' />

  </sequence>
</process>
}

}
