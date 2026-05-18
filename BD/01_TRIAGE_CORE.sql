-- ============================================================================
-- BASE DE DATOS: TRIAGE_CORE
-- Descripcion: Tablas principales del sistema de triage autonomo.
--              Almacena pacientes, sesiones de triage, clasificaciones ESI
--              y la relacion con TrakCare.
-- Plataforma: InterSystems IRIS
-- Namespace: TRIAGE
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Patient.Demographics
-- Datos demograficos del paciente sincronizados desde TrakCare
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Patient.Demographics (
    ID              BIGINT IDENTITY PRIMARY KEY,
    RUT             VARCHAR(12) NOT NULL UNIQUE,
    FirstName       VARCHAR(100) NOT NULL,
    LastName        VARCHAR(100) NOT NULL,
    DateOfBirth     DATE NOT NULL,
    Gender          VARCHAR(10),
    Phone           VARCHAR(20),
    Email           VARCHAR(150),
    Address         VARCHAR(300),
    TrakCareID      VARCHAR(50),                    -- ID en TrakCare HIS
    InsuranceType   VARCHAR(30),                    -- FONASA, ISAPRE, etc.
    BloodType       VARCHAR(5),
    Allergies       TEXT,
    IsFrequent      BOOLEAN DEFAULT FALSE,          -- Paciente recurrente
    LastVisitDate   TIMESTAMP,
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UpdatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_patient_rut ON Patient.Demographics (RUT);
CREATE INDEX IF NOT EXISTS idx_patient_trakcare ON Patient.Demographics (TrakCareID);

-- ----------------------------------------------------------------------------
-- TABLA: Triage.Session
-- Cada sesion de triage en el kiosco (una por paciente por visita)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Triage.Session (
    ID              BIGINT IDENTITY PRIMARY KEY,
    SessionUUID     VARCHAR(36) NOT NULL UNIQUE,    -- UUID v4
    PatientRUT      VARCHAR(12) NOT NULL,
    KioscoID        VARCHAR(20) NOT NULL,           -- Identificador del kiosco fisico
    -- Timestamps del flujo
    StartedAt       TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    IdentifiedAt    TIMESTAMP,                      -- Momento de verificacion facial
    VitalsAt        TIMESTAMP,                      -- Signos vitales capturados
    ClassifiedAt    TIMESTAMP,                      -- Clasificacion ESI generada
    ConfirmedAt     TIMESTAMP,                      -- Enfermera confirmo/override
    CompletedAt     TIMESTAMP,                      -- Registro en TrakCare exitoso
    -- Estado
    Status          VARCHAR(20) DEFAULT 'STARTED',  -- STARTED|IDENTIFIED|VITALS|CLASSIFIED|CONFIRMED|COMPLETED|FAILED|MANUAL
    FailureReason   VARCHAR(300),
    -- Identificacion
    IdentMethod     VARCHAR(20),                    -- FACE_AUTO|FACE_MANUAL|CARNET|MANUAL
    FaceScore       DECIMAL(4,3),                   -- Score de similitud facial
    -- Clasificacion
    ESILevel        INT,                            -- 1-5
    ESIConfidence   DECIMAL(4,3),                   -- Confianza del modelo (0-1)
    ESIModelVersion VARCHAR(20),                    -- Version del modelo usado
    -- Override
    WasOverridden   BOOLEAN DEFAULT FALSE,
    OverrideESI     INT,                            -- Nivel ESI corregido por enfermera
    OverrideReason  VARCHAR(300),
    OverrideNurseID VARCHAR(50),
    -- TrakCare
    TrakCareACK     BOOLEAN DEFAULT FALSE,
    TrakCareRegID   VARCHAR(50),                    -- ID del registro en TrakCare
    -- Duraciones calculadas (ms)
    TotalDurationMs INT,
    IdentDurationMs INT,
    VitalsDurationMs INT,
    ClassifyDurationMs INT,
    -- Foreign keys
    CONSTRAINT fk_session_patient FOREIGN KEY (PatientRUT) REFERENCES Patient.Demographics(RUT)
);

CREATE INDEX IF NOT EXISTS idx_session_uuid ON Triage.Session (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_session_patient ON Triage.Session (PatientRUT);
CREATE INDEX IF NOT EXISTS idx_session_date ON Triage.Session (StartedAt);
CREATE INDEX IF NOT EXISTS idx_session_status ON Triage.Session (Status);
CREATE INDEX IF NOT EXISTS idx_session_esi ON Triage.Session (ESILevel);

-- ----------------------------------------------------------------------------
-- TABLA: Triage.VitalSigns
-- Signos vitales capturados por sensores IoT del kiosco
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Triage.VitalSigns (
    ID              BIGINT IDENTITY PRIMARY KEY,
    SessionUUID     VARCHAR(36) NOT NULL,
    -- Signos vitales
    HeartRate       INT,                            -- BPM
    SystolicBP      INT,                            -- mmHg
    DiastolicBP     INT,                            -- mmHg
    Temperature     DECIMAL(4,2),                   -- Celsius
    SpO2            INT,                            -- Porcentaje
    RespiratoryRate INT,                            -- Respiraciones/min
    PainLevel       INT,                            -- Escala 0-10 (auto-reportado)
    GlasgowScore    INT,                            -- Escala de coma Glasgow (3-15)
    -- Metadata
    DeviceIDs       VARCHAR(200),                   -- IDs de sensores IoT usados
    CaptureQuality  VARCHAR(10) DEFAULT 'GOOD',     -- GOOD|PARTIAL|POOR
    CapturedAt      TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_vitals_session FOREIGN KEY (SessionUUID) REFERENCES Triage.Session(SessionUUID)
);

CREATE INDEX IF NOT EXISTS idx_vitals_session ON Triage.VitalSigns (SessionUUID);

-- ----------------------------------------------------------------------------
-- TABLA: Triage.ConversationLog
-- Registro de la conversacion LLM con el paciente
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Triage.ConversationLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    SessionUUID     VARCHAR(36) NOT NULL,
    TurnIndex       INT NOT NULL,                   -- Orden del turno en la conversacion
    Role            VARCHAR(10) NOT NULL,           -- SYSTEM|ASSISTANT|PATIENT
    Message         TEXT NOT NULL,
    -- Metadata del LLM
    TokensUsed      INT,
    LatencyMs       INT,
    ModelUsed       VARCHAR(50),
    RAGChunksUsed   VARCHAR(200),                   -- IDs de chunks usados para RAG
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_conv_session FOREIGN KEY (SessionUUID) REFERENCES Triage.Session(SessionUUID)
);

CREATE INDEX IF NOT EXISTS idx_conv_session ON Triage.ConversationLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_conv_turn ON Triage.ConversationLog (SessionUUID, TurnIndex);

-- ----------------------------------------------------------------------------
-- TABLA: Triage.Classification
-- Resultado detallado de la clasificacion ESI con explicabilidad
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Triage.Classification (
    ID              BIGINT IDENTITY PRIMARY KEY,
    SessionUUID     VARCHAR(36) NOT NULL,
    -- Resultado
    PredictedESI    INT NOT NULL,                   -- 1-5
    Confidence      DECIMAL(4,3) NOT NULL,          -- 0.000 - 1.000
    -- Probabilidades por clase
    ProbESI1        DECIMAL(4,3),
    ProbESI2        DECIMAL(4,3),
    ProbESI3        DECIMAL(4,3),
    ProbESI4        DECIMAL(4,3),
    ProbESI5        DECIMAL(4,3),
    -- Explicabilidad (SHAP)
    TopFeature1     VARCHAR(50),
    TopFeature1SHAP DECIMAL(6,4),
    TopFeature2     VARCHAR(50),
    TopFeature2SHAP DECIMAL(6,4),
    TopFeature3     VARCHAR(50),
    TopFeature3SHAP DECIMAL(6,4),
    -- Metadata del modelo
    ModelVersion    VARCHAR(20) NOT NULL,
    ModelType       VARCHAR(30) DEFAULT 'XGBoost',
    InferenceMs     INT,
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_class_session FOREIGN KEY (SessionUUID) REFERENCES Triage.Session(SessionUUID)
);

CREATE INDEX IF NOT EXISTS idx_class_session ON Triage.Classification (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_class_model ON Triage.Classification (ModelVersion);
