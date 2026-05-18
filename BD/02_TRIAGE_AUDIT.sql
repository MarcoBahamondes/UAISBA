-- ============================================================================
-- BASE DE DATOS: TRIAGE_AUDIT
-- Descripcion: Trazabilidad completa y auditoria de todas las operaciones
--              del sistema de triage autonomo. Registra cada decision,
--              acceso, cambio y evento para cumplir normativa MINSAL/JCI.
-- Plataforma: InterSystems IRIS
-- Namespace: TRIAGE
-- Retencion: 5 anios conforme a normativa
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Audit.AccessLog
-- Registro de cada acceso al sistema (login, consulta de datos, etc.)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.AccessLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UserID          VARCHAR(50) NOT NULL,           -- ID del usuario (enfermera, admin, sistema)
    UserRole        VARCHAR(30) NOT NULL,           -- NURSE|ADMIN|SYSTEM|KIOSCO|API
    Action          VARCHAR(50) NOT NULL,           -- LOGIN|QUERY|UPDATE|DELETE|EXPORT
    Resource        VARCHAR(100) NOT NULL,          -- Tabla o recurso accedido
    ResourceID      VARCHAR(50),                    -- ID del registro accedido
    PatientRUT      VARCHAR(12),                    -- RUT del paciente involucrado (si aplica)
    IPAddress       VARCHAR(45),                    -- IPv4 o IPv6
    SessionToken    VARCHAR(100),
    Success         BOOLEAN DEFAULT TRUE,
    FailureReason   VARCHAR(200),
    Details         TEXT                            -- JSON con detalles adicionales
);

CREATE INDEX IF NOT EXISTS idx_access_time ON Audit.AccessLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_access_user ON Audit.AccessLog (UserID);
CREATE INDEX IF NOT EXISTS idx_access_patient ON Audit.AccessLog (PatientRUT);
CREATE INDEX IF NOT EXISTS idx_access_action ON Audit.AccessLog (Action);
CREATE INDEX IF NOT EXISTS idx_access_failures ON Audit.AccessLog (Success) WHERE Success = FALSE;

-- ----------------------------------------------------------------------------
-- TABLA: Audit.DecisionLog
-- Registro de cada decision tomada por el sistema o por humanos
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.DecisionLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36) NOT NULL,
    DecisionType    VARCHAR(30) NOT NULL,           -- CLASSIFY|OVERRIDE|ESCALATE|ROUTE|FALLBACK|BLOCK
    DecisionMaker   VARCHAR(20) NOT NULL,           -- SYSTEM|NURSE|DOCTOR|ORCHESTRATOR|FISCAL
    -- Contexto de la decision
    InputSummary    TEXT,                           -- Resumen de datos de entrada
    OutputSummary   TEXT,                           -- Resultado de la decision
    Confidence      DECIMAL(4,3),                   -- Nivel de confianza (si aplica)
    -- Justificacion
    Reason          VARCHAR(500),                   -- Motivo de la decision
    RuleApplied     VARCHAR(100),                   -- Business Rule que se aplico
    -- Resultado
    WasCorrect      BOOLEAN,                        -- Se determino a posteriori si fue correcta
    CorrectedBy     VARCHAR(50),                    -- Quien corrigio (si aplica)
    CorrectedAt     TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_decision_session ON Audit.DecisionLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_decision_type ON Audit.DecisionLog (DecisionType);
CREATE INDEX IF NOT EXISTS idx_decision_time ON Audit.DecisionLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_decision_overrides ON Audit.DecisionLog (DecisionType) WHERE DecisionType = 'OVERRIDE';

-- ----------------------------------------------------------------------------
-- TABLA: Audit.FiscalLog
-- Veredictos del Agente Fiscalizador (Paso 5)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.FiscalLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36) NOT NULL,
    ResponseHash    VARCHAR(64) NOT NULL,           -- SHA-256 de la respuesta evaluada
    -- Veredictos por dimension
    VeracityScore   DECIMAL(3,2),                   -- 0.00 a 1.00
    VeracityVerdict VARCHAR(10),                    -- PASS|WARN|BLOCK
    PIIDetected     BOOLEAN DEFAULT FALSE,
    PIIFields       VARCHAR(200),                   -- Campos PII encontrados
    PIIAction       VARCHAR(10),                    -- PASS|REDACT|BLOCK
    ToneScore       DECIMAL(3,2),
    ToneVerdict     VARCHAR(10),                    -- PASS|REWRITE|BLOCK
    HallucinScore   DECIMAL(3,2),                   -- 0.00 a 1.00
    HallucinVerdict VARCHAR(10),                    -- PASS|FLAG|BLOCK
    PolicyVerdict   VARCHAR(10),                    -- PASS|REDIRECT|BLOCK
    PolicyViolation VARCHAR(200),                   -- Tipo de violacion si aplica
    -- Accion final
    FinalAction     VARCHAR(10) NOT NULL,           -- DELIVER|REWRITE|BLOCK
    BlockReason     VARCHAR(300),
    RewrittenText   TEXT,                           -- Texto reescrito (si fue REWRITE)
    -- Metadata
    ModelVersion    VARCHAR(20),
    ProcessingMs    INT,
    NurseOverride   BOOLEAN DEFAULT FALSE           -- Enfermera sobreescribio el veredicto
);

CREATE INDEX IF NOT EXISTS idx_fiscal_session ON Audit.FiscalLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_fiscal_blocks ON Audit.FiscalLog (FinalAction) WHERE FinalAction = 'BLOCK';
CREATE INDEX IF NOT EXISTS idx_fiscal_time ON Audit.FiscalLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_fiscal_pii ON Audit.FiscalLog (PIIDetected) WHERE PIIDetected = TRUE;

-- ----------------------------------------------------------------------------
-- TABLA: Audit.OverrideLog
-- Detalle especifico de cada override de enfermera sobre el sistema
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.OverrideLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36) NOT NULL,
    NurseID         VARCHAR(50) NOT NULL,
    NurseName       VARCHAR(100),
    -- Override de clasificacion
    SystemESI       INT NOT NULL,                   -- Lo que dijo el sistema
    SystemConfidence DECIMAL(4,3),
    NurseESI        INT NOT NULL,                   -- Lo que decidio la enfermera
    -- Justificacion (obligatoria)
    Reason          VARCHAR(500) NOT NULL,
    Category        VARCHAR(30),                    -- CLINICAL_SIGN|HISTORY|INTUITION|PROTOCOL|ERROR
    -- Contexto clinico adicional
    AdditionalObs   TEXT,                           -- Observaciones no capturadas por el sistema
    -- Para analisis de drift
    WasReviewed     BOOLEAN DEFAULT FALSE,
    ReviewerID      VARCHAR(50),
    ReviewOutcome   VARCHAR(20),                    -- AGREE_NURSE|AGREE_SYSTEM|INCONCLUSIVE
    ReviewedAt      TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_override_session ON Audit.OverrideLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_override_nurse ON Audit.OverrideLog (NurseID);
CREATE INDEX IF NOT EXISTS idx_override_time ON Audit.OverrideLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_override_unreviewed ON Audit.OverrideLog (WasReviewed) WHERE WasReviewed = FALSE;

-- ----------------------------------------------------------------------------
-- TABLA: Audit.SystemEventLog
-- Eventos de sistema: inicios, caidas, integraciones, errores
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.SystemEventLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    EventType       VARCHAR(30) NOT NULL,           -- STARTUP|SHUTDOWN|ERROR|WARNING|INTEGRATION|DEPLOY|FAILOVER
    Severity        VARCHAR(10) NOT NULL,           -- INFO|WARN|ERROR|CRITICAL
    Source          VARCHAR(50) NOT NULL,           -- Componente que genero el evento
    Message         VARCHAR(500) NOT NULL,
    Details         TEXT,                           -- JSON con detalles tecnicos
    CorrelationID   VARCHAR(36),                    -- Para agrupar eventos relacionados
    Resolved        BOOLEAN DEFAULT FALSE,
    ResolvedAt      TIMESTAMP,
    ResolvedBy      VARCHAR(50)
);

CREATE INDEX IF NOT EXISTS idx_sysevt_time ON Audit.SystemEventLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_sysevt_type ON Audit.SystemEventLog (EventType);
CREATE INDEX IF NOT EXISTS idx_sysevt_severity ON Audit.SystemEventLog (Severity);
CREATE INDEX IF NOT EXISTS idx_sysevt_unresolved ON Audit.SystemEventLog (Resolved) WHERE Resolved = FALSE;

-- ----------------------------------------------------------------------------
-- TABLA: Audit.DataChangeLog
-- CDC (Change Data Capture) para tablas criticas
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Audit.DataChangeLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    TableName       VARCHAR(100) NOT NULL,
    RecordID        VARCHAR(50) NOT NULL,
    Operation       VARCHAR(10) NOT NULL,           -- INSERT|UPDATE|DELETE
    ChangedBy       VARCHAR(50) NOT NULL,
    OldValues       TEXT,                           -- JSON con valores anteriores
    NewValues       TEXT,                           -- JSON con valores nuevos
    ChangeReason    VARCHAR(200)
);

CREATE INDEX IF NOT EXISTS idx_cdc_table ON Audit.DataChangeLog (TableName);
CREATE INDEX IF NOT EXISTS idx_cdc_record ON Audit.DataChangeLog (TableName, RecordID);
CREATE INDEX IF NOT EXISTS idx_cdc_time ON Audit.DataChangeLog (Timestamp);
