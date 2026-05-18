-- ============================================================================
-- BASE DE DATOS: TRIAGE_VECTORDB
-- Descripcion: Modelo de base de datos vectorial para IRIS Vector Search.
--              Contiene embeddings faciales (identidad), embeddings de
--              conocimiento (RAG), y embeddings de sesiones para analisis.
-- Plataforma: InterSystems IRIS con Vector Search habilitado
-- Namespace: TRIAGE
-- Requisito: IRIS 2024.1+ con soporte VECTOR nativo
-- ============================================================================

-- ============================================================================
-- SECCION 1: EMBEDDINGS FACIALES (Verificacion de Identidad)
-- Modelo: FaceNet InceptionResnetV1 (512 dimensiones)
-- Uso: Comparar foto del carnet vs captura en vivo del kiosco
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Vector.FaceEmbedding
-- Embedding facial almacenado por paciente
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.FaceEmbedding (
    ID              BIGINT IDENTITY PRIMARY KEY,
    RUT             VARCHAR(12) NOT NULL,
    Embedding       VECTOR(DOUBLE, 512) NOT NULL,   -- FaceNet output
    Source          VARCHAR(20) DEFAULT 'carnet',    -- carnet|live|averaged|updated
    Quality         DECIMAL(3,2),                    -- Calidad de la imagen fuente (0-1)
    CaptureCount    INT DEFAULT 1,                   -- Veces que se ha promediado
    -- Metadata
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UpdatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    ExpiresAt       TIMESTAMP,                       -- Fecha de expiracion (renovacion carnet)
    IsActive        BOOLEAN DEFAULT TRUE,
    -- Constraint
    CONSTRAINT unique_face_rut UNIQUE (RUT)
);

-- Indice vectorial para busqueda de similitud facial
CREATE INDEX IF NOT EXISTS idx_face_vector
    ON Vector.FaceEmbedding (Embedding)
    USING VECTORINDEX;

CREATE INDEX IF NOT EXISTS idx_face_rut ON Vector.FaceEmbedding (RUT);
CREATE INDEX IF NOT EXISTS idx_face_active ON Vector.FaceEmbedding (IsActive) WHERE IsActive = TRUE;

-- ----------------------------------------------------------------------------
-- TABLA: Vector.FaceVerificationLog
-- Log de cada verificacion facial realizada
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.FaceVerificationLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36) NOT NULL,
    PatientRUT      VARCHAR(12) NOT NULL,
    -- Resultado
    SimilarityScore DECIMAL(4,3) NOT NULL,          -- Score coseno (0-1)
    Verdict         VARCHAR(15) NOT NULL,           -- VERIFIED|PROBABLE|REJECTED
    Method          VARCHAR(20) NOT NULL,           -- FACE_AUTO|FACE_CONFIRM|CARNET_FALLBACK
    -- Performance
    EmbedLatencyMs  INT,                            -- Tiempo de generar embedding live
    SearchLatencyMs INT,                            -- Tiempo de busqueda vectorial
    TotalLatencyMs  INT,
    -- Debug
    LiveQuality     DECIMAL(3,2),                    -- Calidad del frame live
    LightingScore   DECIMAL(3,2),                    -- Condiciones de iluminacion
    FaceDetected    BOOLEAN DEFAULT TRUE
);

CREATE INDEX IF NOT EXISTS idx_facelog_session ON Vector.FaceVerificationLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_facelog_rut ON Vector.FaceVerificationLog (PatientRUT);
CREATE INDEX IF NOT EXISTS idx_facelog_verdict ON Vector.FaceVerificationLog (Verdict);
CREATE INDEX IF NOT EXISTS idx_facelog_rejected ON Vector.FaceVerificationLog (Verdict) WHERE Verdict = 'REJECTED';

-- ============================================================================
-- SECCION 2: EMBEDDINGS DE CONOCIMIENTO (RAG / Busqueda Semantica KNN)
-- Modelo: all-MiniLM-L6-v2 (384 dimensiones)
-- Uso: Busqueda semantica de protocolos ESI, guias clinicas, FAQs
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Vector.KnowledgeDocument
-- Documentos fuente de la base de conocimiento
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.KnowledgeDocument (
    ID              BIGINT IDENTITY PRIMARY KEY,
    DocID           VARCHAR(50) NOT NULL UNIQUE,     -- Identificador unico del doc
    Title           VARCHAR(200) NOT NULL,
    Category        VARCHAR(30) NOT NULL,           -- PROTOCOL|GUIDE|FAQ|CASE|MANUAL|POLICY
    Area            VARCHAR(50) NOT NULL,           -- urgencias_adulto|pediatria|triage_general
    Version         VARCHAR(20) NOT NULL,
    Status          VARCHAR(10) DEFAULT 'ACTIVE',   -- ACTIVE|DRAFT|RETIRED|ARCHIVED
    EvidenceLevel   VARCHAR(5),                     -- A|B|C|D (nivel de evidencia clinica)
    Author          VARCHAR(100),
    ApprovedBy      VARCHAR(100),
    ApprovedAt      TIMESTAMP,
    -- Contenido
    FullText        TEXT,                            -- Texto completo del documento
    TotalChunks     INT DEFAULT 0,                  -- Cantidad de chunks generados
    -- Metadata
    SourceFile      VARCHAR(200),                    -- Archivo fuente original
    Language        VARCHAR(5) DEFAULT 'es',
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UpdatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    RetiredAt       TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_knowdoc_id ON Vector.KnowledgeDocument (DocID);
CREATE INDEX IF NOT EXISTS idx_knowdoc_category ON Vector.KnowledgeDocument (Category);
CREATE INDEX IF NOT EXISTS idx_knowdoc_area ON Vector.KnowledgeDocument (Area);
CREATE INDEX IF NOT EXISTS idx_knowdoc_status ON Vector.KnowledgeDocument (Status);

-- ----------------------------------------------------------------------------
-- TABLA: Vector.KnowledgeChunk
-- Chunks de documentos con sus embeddings vectoriales
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.KnowledgeChunk (
    ID              BIGINT IDENTITY PRIMARY KEY,
    DocID           VARCHAR(50) NOT NULL,            -- FK al documento padre
    ChunkIndex      INT NOT NULL,                   -- Posicion del chunk en el doc
    -- Contenido
    ChunkText       TEXT NOT NULL,                   -- Texto del fragmento (max 512 tokens)
    TokenCount      INT,                            -- Cantidad de tokens
    -- Embedding
    Embedding       VECTOR(DOUBLE, 384) NOT NULL,   -- all-MiniLM-L6-v2 output
    -- Metadata heredada del documento (denormalizada para filtrado rapido)
    Metadata_Area       VARCHAR(50) NOT NULL,
    Metadata_Category   VARCHAR(30) NOT NULL,
    Metadata_Version    VARCHAR(20),
    Metadata_Status     VARCHAR(10) DEFAULT 'ACTIVE',
    Metadata_EvidenceLevel VARCHAR(5),
    -- Metadata del chunk
    ChunkType       VARCHAR(20) DEFAULT 'TEXT',     -- TEXT|TABLE|LIST|HEADER|CODE
    PageNumber      INT,
    SectionTitle    VARCHAR(200),
    -- Control
    EmbedModel      VARCHAR(50) DEFAULT 'all-MiniLM-L6-v2',
    EmbedVersion    VARCHAR(10) DEFAULT 'v1',
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    -- Constraints
    CONSTRAINT fk_chunk_doc FOREIGN KEY (DocID) REFERENCES Vector.KnowledgeDocument(DocID),
    CONSTRAINT unique_chunk UNIQUE (DocID, ChunkIndex)
);

-- Indice vectorial HNSW para busqueda KNN semantica
CREATE INDEX IF NOT EXISTS idx_knowledge_vector
    ON Vector.KnowledgeChunk (Embedding)
    USING VECTORINDEX;

CREATE INDEX IF NOT EXISTS idx_chunk_doc ON Vector.KnowledgeChunk (DocID);
CREATE INDEX IF NOT EXISTS idx_chunk_area_status ON Vector.KnowledgeChunk (Metadata_Area, Metadata_Status);
CREATE INDEX IF NOT EXISTS idx_chunk_category ON Vector.KnowledgeChunk (Metadata_Category);

-- ----------------------------------------------------------------------------
-- TABLA: Vector.SearchLog
-- Log de busquedas semanticas realizadas (para optimizacion)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.SearchLog (
    ID              BIGINT IDENTITY PRIMARY KEY,
    Timestamp       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    SessionUUID     VARCHAR(36),
    -- Query
    QueryText       VARCHAR(500) NOT NULL,
    QueryVector     VECTOR(DOUBLE, 384),            -- Vector de la query (opcional)
    -- Parametros
    K               INT NOT NULL DEFAULT 5,
    Filters         VARCHAR(300),                    -- Filtros aplicados (JSON)
    UsedRerank      BOOLEAN DEFAULT FALSE,
    -- Resultados
    TopScore        DECIMAL(4,3),                    -- Score del mejor resultado
    BottomScore     DECIMAL(4,3),                    -- Score del ultimo resultado
    ResultCount     INT,                             -- Resultados retornados
    ChunkIDs        VARCHAR(500),                    -- IDs de chunks retornados
    -- Performance
    EmbedLatencyMs  INT,                             -- Tiempo de embedding de query
    SearchLatencyMs INT,                             -- Tiempo de busqueda vectorial
    RerankLatencyMs INT,                             -- Tiempo de re-ranking
    TotalLatencyMs  INT,
    -- Feedback (para mejorar el sistema)
    WasHelpful      BOOLEAN,                         -- El resultado fue util?
    FeedbackSource  VARCHAR(20)                      -- NURSE|SYSTEM|LLM
);

CREATE INDEX IF NOT EXISTS idx_search_time ON Vector.SearchLog (Timestamp);
CREATE INDEX IF NOT EXISTS idx_search_session ON Vector.SearchLog (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_search_feedback ON Vector.SearchLog (WasHelpful) WHERE WasHelpful = FALSE;

-- ============================================================================
-- SECCION 3: EMBEDDINGS DE SESIONES (Analisis y Deteccion de Patrones)
-- Modelo: Custom embedding de sesion (128 dimensiones)
-- Uso: Detectar patrones anomalos, pacientes similares, clustering
-- ============================================================================

-- ----------------------------------------------------------------------------
-- TABLA: Vector.SessionEmbedding
-- Representacion vectorial de cada sesion de triage completa
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS Vector.SessionEmbedding (
    ID              BIGINT IDENTITY PRIMARY KEY,
    SessionUUID     VARCHAR(36) NOT NULL UNIQUE,
    -- Embedding de la sesion completa
    Embedding       VECTOR(DOUBLE, 128) NOT NULL,   -- Custom session encoder
    -- Features usadas para generar el embedding
    ESILevel        INT,
    AgeGroup        VARCHAR(10),                    -- INFANT|CHILD|ADULT|ELDERLY
    VitalsNormalized VARCHAR(200),                  -- JSON con vitales normalizados
    SymptomKeywords VARCHAR(300),                   -- Keywords extraidos
    -- Clustering
    ClusterID       INT,                            -- Cluster asignado
    IsOutlier       BOOLEAN DEFAULT FALSE,          -- Fuera de clusters conocidos
    OutlierScore    DECIMAL(4,3),                   -- Distancia al centroide mas cercano
    -- Metadata
    CreatedAt       TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    ModelVersion    VARCHAR(20) DEFAULT 'session-enc-v1'
);

-- Indice vectorial para buscar sesiones similares
CREATE INDEX IF NOT EXISTS idx_session_vector
    ON Vector.SessionEmbedding (Embedding)
    USING VECTORINDEX;

CREATE INDEX IF NOT EXISTS idx_session_emb_uuid ON Vector.SessionEmbedding (SessionUUID);
CREATE INDEX IF NOT EXISTS idx_session_emb_cluster ON Vector.SessionEmbedding (ClusterID);
CREATE INDEX IF NOT EXISTS idx_session_emb_outlier ON Vector.SessionEmbedding (IsOutlier) WHERE IsOutlier = TRUE;

-- ============================================================================
-- SECCION 4: QUERIES DE UTILIDAD VECTORIAL
-- Ejemplos de consultas frecuentes usando IRIS Vector Search
-- ============================================================================

-- Query: Verificar identidad facial
-- SELECT RUT, VECTOR_COSINE(Embedding, :liveVector) AS Score
-- FROM Vector.FaceEmbedding
-- WHERE IsActive = TRUE
--   AND VECTOR_COSINE(Embedding, :liveVector) > 0.85
-- ORDER BY Score DESC
-- FETCH FIRST 1 ROWS ONLY;

-- Query: Busqueda semantica KNN con filtros
-- SELECT DocID, ChunkIndex, ChunkText,
--        VECTOR_COSINE(Embedding, :queryVector) AS Score
-- FROM Vector.KnowledgeChunk
-- WHERE Metadata_Status = 'ACTIVE'
--   AND Metadata_Area IN ('urgencias_adulto', 'triage_general')
--   AND VECTOR_COSINE(Embedding, :queryVector) > 0.60
-- ORDER BY Score DESC
-- FETCH FIRST 5 ROWS ONLY;

-- Query: Encontrar sesiones similares (para deteccion de patrones)
-- SELECT SessionUUID, ESILevel,
--        VECTOR_COSINE(Embedding, :currentSessionVector) AS Similarity
-- FROM Vector.SessionEmbedding
-- WHERE VECTOR_COSINE(Embedding, :currentSessionVector) > 0.80
-- ORDER BY Similarity DESC
-- FETCH FIRST 10 ROWS ONLY;

-- Query: Detectar outliers (sesiones anomalas)
-- SELECT SessionUUID, OutlierScore, ESILevel
-- FROM Vector.SessionEmbedding
-- WHERE IsOutlier = TRUE
--   AND CreatedAt > DATEADD('day', -7, CURRENT_TIMESTAMP)
-- ORDER BY OutlierScore DESC;
