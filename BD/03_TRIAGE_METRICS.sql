-- ============================================================================
-- BASE DE DATOS: TRIAGE_METRICS
-- Descripcion: Metricas operacionales del agente de triage. Almacena KPIs,
--              rendimiento del modelo, latencias, throughput y metricas de
--              negocio para dashboards Grafana y reporteria directiva.
-- Plataforma: InterSystems IRIS
-- Namespace: TRIAGE
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.AgentPerformance
-- Metricas de rendimiento por sesion del agente
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.AgentPerformance (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36) NOT NULL,
    KioscoID        VARCHAR(20) NOT NULL,
    -- Latencias (milisegundos)
    LatencyFaceVerify   INT,                        -- Verificacion facial total
    LatencyTrakCareRead INT,                        -- Lectura de TrakCare
    LatencyVitals       INT,                        -- Captura signos vitales
    LatencyLLM          INT,                        -- Respuesta del LLM
    LatencyClassify     INT,                        -- Clasificacion ML
    LatencyTrakCareWrite INT,                       -- Escritura en TrakCare
    LatencyFiscal       INT,                        -- Pipeline fiscalizador
    LatencyTotal        INT,                        -- Sesion completa
    -- Tokens LLM
    LLMTokensInput      INT,
    LLMTokensOutput     INT,
    LLMTurns            INT,                        -- Turnos de conversacion
    -- Exito
    FlowCompleted       BOOLEAN DEFAULT TRUE,
    FailurePoint        VARCHAR(50),                -- Donde fallo (si aplica)
    RetriesNeeded       INT DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_perf_time ON Metrics.AgentPerformance (Timestamp);
CREATE INDEX IF NOT EXISTS idx_perf_session ON Metrics.AgentPerformance (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_perf_kiosco ON Metrics.AgentPerformance (KioscoID);
CREATE INDEX IF NOT EXISTS idx_perf_failures ON Metrics.AgentPerformance (FlowCompleted) WHERE FlowCompleted = FALSE;

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.ModelAccuracy
-- Metricas de precision del modelo ESI a lo largo del tiempo
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.ModelAccuracy (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    ModelVersion    VARCHAR(20) NOT NULL,
    PeriodStart     TIMESTAMP NOT NULL,             -- Inicio del periodo de medicion
    PeriodEnd       TIMESTAMP NOT NULL,             -- Fin del periodo
    -- Volumenes
    TotalPredictions    INT NOT NULL,
    TotalOverrides      INT NOT NULL,
    -- Concordancia
    ConcordanceRate     DECIMAL(5,3),               -- % de acuerdo sistema-enfermera
    -- Metricas por clase ESI
    AccuracyESI1        DECIMAL(5,3),
    AccuracyESI2        DECIMAL(5,3),
    AccuracyESI3        DECIMAL(5,3),
    AccuracyESI4        DECIMAL(5,3),
    AccuracyESI5        DECIMAL(5,3),
    -- Metricas de confianza
    AvgConfidence       DECIMAL(4,3),
    AvgConfidenceCorrect DECIMAL(4,3),              -- Confianza cuando acierta
    AvgConfidenceWrong   DECIMAL(4,3),              -- Confianza cuando falla
    -- Drift detection
    DriftScore          DECIMAL(4,3),               -- 0 = sin drift, 1 = drift severo
    DriftAlert          BOOLEAN DEFAULT FALSE,
    -- Distribucion
    CountESI1           INT DEFAULT 0,
    CountESI2           INT DEFAULT 0,
    CountESI3           INT DEFAULT 0,
    CountESI4           INT DEFAULT 0,
    CountESI5           INT DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_accuracy_model ON Metrics.ModelAccuracy (ModelVersion);
CREATE INDEX IF NOT EXISTS idx_accuracy_time ON Metrics.ModelAccuracy (PeriodStart);
CREATE INDEX IF NOT EXISTS idx_accuracy_drift ON Metrics.ModelAccuracy (DriftAlert) WHERE DriftAlert = TRUE;

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.SystemHealth
-- Estado de salud del sistema capturado periodicamente (cada 60 seg)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.SystemHealth (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    -- IRIS
    IRISStatus          VARCHAR(10) DEFAULT 'UP',   -- UP|DEGRADED|DOWN
    IRISCPUPercent      DECIMAL(5,2),
    IRISMemoryMB        INT,
    IRISConnections     INT,
    IRISQueueDepth      INT,                        -- Mensajes en cola de Production
    -- TrakCare
    TrakCareStatus      VARCHAR(10) DEFAULT 'UP',
    TrakCareLatencyMs   INT,                        -- Ping latency
    TrakCarePendingSync INT DEFAULT 0,              -- Registros pendientes de sync
    -- Kioscos
    KioscosActive       INT,
    KioscosTotal        INT,
    KioscosInError      INT DEFAULT 0,
    -- Modelo ML
    ModelStatus         VARCHAR(10) DEFAULT 'UP',
    ModelInferenceAvgMs INT,
    -- LLM
    LLMStatus           VARCHAR(10) DEFAULT 'UP',
    LLMLatencyAvgMs     INT,
    LLMErrorRate        DECIMAL(5,3) DEFAULT 0,
    -- IoT Sensores
    SensorsActive       INT,
    SensorsTotal        INT,
    SensorsInError      INT DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_health_time ON Metrics.SystemHealth (Timestamp);
CREATE INDEX IF NOT EXISTS idx_health_degraded ON Metrics.SystemHealth (IRISStatus) WHERE IRISStatus != 'UP';

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.BusinessKPIs
-- KPIs de negocio agregados diariamente
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.BusinessKPIs (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Date            DATE NOT NULL UNIQUE,
    -- Volumen
    TotalTriages            INT DEFAULT 0,
    TriagesAutoCompleted    INT DEFAULT 0,          -- Sin intervencion humana (ESI 3-5)
    TriagesManualFallback   INT DEFAULT 0,          -- Requirieron modo manual
    -- Tiempos
    AvgTriageTimeSeconds    INT,                    -- Tiempo promedio de triage
    MedianTriageTimeSeconds INT,
    P95TriageTimeSeconds    INT,                    -- Percentil 95
    -- Calidad
    OverrideRate            DECIMAL(5,3),            -- % de overrides
    OverrideRateESI12       DECIMAL(5,3),            -- Override rate solo en ESI 1-2
    PatientSatisfaction     DECIMAL(3,2),            -- Encuesta post-triage (1-5)
    -- Disponibilidad
    UptimePercent           DECIMAL(6,3),            -- % disponibilidad
    DowntimeMinutes         INT DEFAULT 0,
    IncidentCount           INT DEFAULT 0,
    -- Eficiencia
    PatientsPerHour         DECIMAL(5,2),
    NurseTimesSavedMinutes  INT,                    -- Minutos ahorrados vs manual
    -- Comparacion
    AvgManualTriageTime     INT,                    -- Benchmark: triage manual
    SpeedupFactor           DECIMAL(4,2)            -- Factor de aceleracion
);

CREATE INDEX IF NOT EXISTS idx_kpi_date ON Metrics.BusinessKPIs (Date);

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.AlertHistory
-- Historial de alertas generadas por el sistema
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.AlertHistory (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    AlertType       VARCHAR(30) NOT NULL,           -- SLA_BREACH|DRIFT|DOWNTIME|ERROR_RATE|QUEUE_FULL
    Severity        VARCHAR(10) NOT NULL,           -- LOW|MEDIUM|HIGH|CRITICAL
    Source          VARCHAR(50) NOT NULL,           -- Componente que la genero
    Message         VARCHAR(500) NOT NULL,
    MetricName      VARCHAR(50),                    -- Metrica que disparo la alerta
    MetricValue     DECIMAL(10,3),                  -- Valor que supero el umbral
    ThresholdValue  DECIMAL(10,3),                  -- Umbral configurado
    -- Resolucion
    AcknowledgedAt  TIMESTAMP,
    AcknowledgedBy  VARCHAR(50),
    ResolvedAt      TIMESTAMP,
    ResolvedBy      VARCHAR(50),
    Resolution      VARCHAR(300),
    -- Escalamiento
    EscalationLevel INT DEFAULT 0,                  -- 0=no escalada, 1=team, 2=manager, 3=director
    NotifiedChannels VARCHAR(200)                   -- EMAIL|SLACK|PAGER|SMS
);

CREATE INDEX IF NOT EXISTS idx_alert_time ON Metrics.AlertHistory (Timestamp);
CREATE INDEX IF NOT EXISTS idx_alert_type ON Metrics.AlertHistory (AlertType);
CREATE INDEX IF NOT EXISTS idx_alert_severity ON Metrics.AlertHistory (Severity);
CREATE INDEX IF NOT EXISTS idx_alert_unresolved ON Metrics.AlertHistory (ResolvedAt) WHERE ResolvedAt IS NULL;

-- ----------------------------------------------------------------------------
-- TABLA: Metrics.SLATracking
-- Seguimiento de cumplimiento de SLAs por operacion
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Metrics.SLATracking (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    OperationName   VARCHAR(50) NOT NULL,           -- Nombre de la operacion
    SLATargetMs     INT NOT NULL,                   -- SLA objetivo (ms)
    ActualMs        INT NOT NULL,                   -- Tiempo real (ms)
    SLAMet          BOOLEAN NOT NULL,               -- Cumplio el SLA?
    SessionUUID     VARCHAR(36),
    -- Para calculo de porcentaje
    PeriodDate      DATE NOT NULL,
    CONSTRAINT unique_sla_entry UNIQUE (SessionUUID, OperationName)
);

CREATE INDEX IF NOT EXISTS idx_sla_operation ON Metrics.SLATracking (OperationName);
CREATE INDEX IF NOT EXISTS idx_sla_date ON Metrics.SLATracking (PeriodDate);
CREATE INDEX IF NOT EXISTS idx_sla_breaches ON Metrics.SLATracking (SLAMet) WHERE SLAMet = FALSE;
