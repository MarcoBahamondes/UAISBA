-- ============================================================================
-- BASE DE DATOS: TRIAGE_VIEWS
-- Descripcion: Vistas SQL para dashboards, reporteria y consultas frecuentes.
--              Estas vistas consolidan datos de las 4 bases anteriores para
--              facilitar el consumo por Grafana, Power BI y reportes MINSAL.
-- Plataforma: InterSystems IRIS
-- Namespace: TRIAGE
-- ============================================================================

-- ----------------------------------------------------------------------------
-- VISTA: Resumen diario de operaciones (para dashboard directivo)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.DailyOperationsSummary AS
SELECT
    CAST(s.StartedAt AS DATE) AS TriageDate,
    COUNT(*) AS TotalSessions,
    COUNT(CASE WHEN s.Status = 'COMPLETED' THEN 1 END) AS Completed,
    COUNT(CASE WHEN s.Status = 'FAILED' THEN 1 END) AS Failed,
    COUNT(CASE WHEN s.Status = 'MANUAL' THEN 1 END) AS ManualFallback,
    COUNT(CASE WHEN s.WasOverridden = TRUE THEN 1 END) AS Overrides,
    AVG(s.TotalDurationMs) AS AvgDurationMs,
    AVG(s.ESIConfidence) AS AvgModelConfidence,
    COUNT(CASE WHEN s.ESILevel = 1 THEN 1 END) AS CountESI1,
    COUNT(CASE WHEN s.ESILevel = 2 THEN 1 END) AS CountESI2,
    COUNT(CASE WHEN s.ESILevel = 3 THEN 1 END) AS CountESI3,
    COUNT(CASE WHEN s.ESILevel = 4 THEN 1 END) AS CountESI4,
    COUNT(CASE WHEN s.ESILevel = 5 THEN 1 END) AS CountESI5
FROM Triage.Session s
GROUP BY CAST(s.StartedAt AS DATE);

-- ----------------------------------------------------------------------------
-- VISTA: Override rate por enfermera (para analisis de drift)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.OverrideRateByNurse AS
SELECT
    o.NurseID,
    o.NurseName,
    COUNT(*) AS TotalOverrides,
    COUNT(CASE WHEN o.Category = 'CLINICAL_SIGN' THEN 1 END) AS ClinicalSignOverrides,
    COUNT(CASE WHEN o.Category = 'HISTORY' THEN 1 END) AS HistoryOverrides,
    COUNT(CASE WHEN o.Category = 'INTUITION' THEN 1 END) AS IntuitionOverrides,
    AVG(o.SystemConfidence) AS AvgSystemConfidence,
    COUNT(CASE WHEN o.WasReviewed = TRUE AND o.ReviewOutcome = 'AGREE_NURSE' THEN 1 END) AS ReviewAgreedNurse,
    COUNT(CASE WHEN o.WasReviewed = TRUE AND o.ReviewOutcome = 'AGREE_SYSTEM' THEN 1 END) AS ReviewAgreedSystem
FROM Audit.OverrideLog o
GROUP BY o.NurseID, o.NurseName;

-- ----------------------------------------------------------------------------
-- VISTA: SLA compliance por operacion (ultimos 30 dias)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.SLACompliance30Days AS
SELECT
    OperationName,
    SLATargetMs,
    COUNT(*) AS TotalOperations,
    COUNT(CASE WHEN SLAMet = TRUE THEN 1 END) AS MetSLA,
    CAST(COUNT(CASE WHEN SLAMet = TRUE THEN 1 END) AS DECIMAL) / COUNT(*) * 100 AS CompliancePercent,
    AVG(ActualMs) AS AvgActualMs,
    MAX(ActualMs) AS MaxActualMs
FROM Metrics.SLATracking
WHERE PeriodDate >= DATEADD('day', -30, CURRENT_DATE)
GROUP BY OperationName, SLATargetMs;

-- ----------------------------------------------------------------------------
-- VISTA: Alertas activas sin resolver
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.ActiveAlerts AS
SELECT
    a.ID,
    a.Timestamp,
    a.AlertType,
    a.Severity,
    a.Source,
    a.Message,
    a.MetricName,
    a.MetricValue,
    a.ThresholdValue,
    a.EscalationLevel,
    DATEDIFF('minute', a.Timestamp, CURRENT_TIMESTAMP) AS MinutesSinceAlert
FROM Metrics.AlertHistory a
WHERE a.ResolvedAt IS NULL
ORDER BY
    CASE a.Severity
        WHEN 'CRITICAL' THEN 1
        WHEN 'HIGH' THEN 2
        WHEN 'MEDIUM' THEN 3
        WHEN 'LOW' THEN 4
    END,
    a.Timestamp DESC;

-- ----------------------------------------------------------------------------
-- VISTA: Estado de la base de conocimiento vectorial
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.KnowledgeBaseStatus AS
SELECT
    d.Category,
    d.Area,
    COUNT(DISTINCT d.DocID) AS Documents,
    SUM(d.TotalChunks) AS TotalChunks,
    COUNT(CASE WHEN d.Status = 'ACTIVE' THEN 1 END) AS ActiveDocs,
    COUNT(CASE WHEN d.Status = 'RETIRED' THEN 1 END) AS RetiredDocs,
    MIN(d.UpdatedAt) AS OldestUpdate,
    MAX(d.UpdatedAt) AS NewestUpdate
FROM Vector.KnowledgeDocument d
GROUP BY d.Category, d.Area;

-- ----------------------------------------------------------------------------
-- VISTA: Performance del fiscalizador (ultimos 7 dias)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.FiscalPerformance7Days AS
SELECT
    CAST(f.Timestamp AS DATE) AS FiscalDate,
    COUNT(*) AS TotalEvaluations,
    COUNT(CASE WHEN f.FinalAction = 'DELIVER' THEN 1 END) AS Delivered,
    COUNT(CASE WHEN f.FinalAction = 'REWRITE' THEN 1 END) AS Rewritten,
    COUNT(CASE WHEN f.FinalAction = 'BLOCK' THEN 1 END) AS Blocked,
    AVG(f.VeracityScore) AS AvgVeracityScore,
    AVG(f.HallucinScore) AS AvgHallucinScore,
    COUNT(CASE WHEN f.PIIDetected = TRUE THEN 1 END) AS PIIDetections,
    AVG(f.ProcessingMs) AS AvgProcessingMs
FROM Audit.FiscalLog f
WHERE f.Timestamp >= DATEADD('day', -7, CURRENT_TIMESTAMP)
GROUP BY CAST(f.Timestamp AS DATE);

-- ----------------------------------------------------------------------------
-- VISTA: Sesiones anomalas detectadas por Vector Search
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW Views.AnomalousSessions AS
SELECT
    se.SessionUUID,
    se.ESILevel,
    se.AgeGroup,
    se.OutlierScore,
    se.ClusterID,
    s.StartedAt,
    s.Status,
    s.WasOverridden,
    s.KioscoID
FROM Vector.SessionEmbedding se
JOIN Triage.Session s ON se.SessionUUID = s.SessionUUID
WHERE se.IsOutlier = TRUE
ORDER BY se.OutlierScore DESC;
