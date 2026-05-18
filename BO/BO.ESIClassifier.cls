/// Business Operation: Clasificador ESI (Machine Learning)
/// Ejecuta el modelo XGBoost entrenado para clasificar pacientes
/// en niveles ESI 1-5. Usa IRIS IntegratedML para inferencia y
/// calcula SHAP values para explicabilidad clinica.
Class Triage.BO.ESIClassifier Extends Ens.BusinessOperation
{

Parameter ADAPTER = "Ens.OutboundAdapter";

/// Nombre del modelo en IRIS IntegratedML
Property ModelName As %String [ InitialExpression = "ESI_Classifier_v2" ];

/// Version activa del modelo
Property ModelVersion As %String [ InitialExpression = "2.1.0" ];

/// Umbral de confianza para considerar prediccion valida
Property ConfidenceThreshold As %Numeric [ InitialExpression = 0.60 ];

Parameter SETTINGS = "ModelName:Basic,ModelVersion:Basic,ConfidenceThreshold:Basic";

XData MessageMap
{
<MapItems>
    <MapItem MessageType="Triage.Msg.ClassifyRequest">
        <Method>ClassifyESI</Method>
    </MapItem>
</MapItems>
}

/// Ejecuta la clasificacion ESI usando IRIS IntegratedML
Method ClassifyESI(pRequest As Triage.Msg.ClassifyRequest, Output pResponse As Triage.Msg.ClassificationResult) As %Status
{
    Set tSC = $$$OK
    Set pResponse = ##class(Triage.Msg.ClassificationResult).%New()
    Set tStartTime = $ZHorolog

    Try {
        // Paso 1: Preparar features de entrada
        Set tFeatures = ..PrepareFeatures(pRequest)

        // Paso 2: Ejecutar prediccion con IRIS IntegratedML
        Set tSQL = "SELECT PREDICT(" _ ..ModelName _ ") AS PredictedESI, "
                 _ "PROBABILITY(" _ ..ModelName _ ", 1) AS ProbESI1, "
                 _ "PROBABILITY(" _ ..ModelName _ ", 2) AS ProbESI2, "
                 _ "PROBABILITY(" _ ..ModelName _ ", 3) AS ProbESI3, "
                 _ "PROBABILITY(" _ ..ModelName _ ", 4) AS ProbESI4, "
                 _ "PROBABILITY(" _ ..ModelName _ ", 5) AS ProbESI5 "
                 _ "FROM (SELECT "
                 _ "? AS HeartRate, ? AS SystolicBP, ? AS DiastolicBP, "
                 _ "? AS Temperature, ? AS SpO2, ? AS RespiratoryRate, "
                 _ "? AS PainLevel, ? AS Age, ? AS Gender, "
                 _ "? AS ChiefComplaint, ? AS IsFrequent, ? AS HasAllergies)"

        Set tRS = ##class(%SQL.Statement).%ExecDirect(, tSQL,
            tFeatures.HeartRate,
            tFeatures.SystolicBP,
            tFeatures.DiastolicBP,
            tFeatures.Temperature,
            tFeatures.SpO2,
            tFeatures.RespiratoryRate,
            tFeatures.PainLevel,
            tFeatures.Age,
            tFeatures.Gender,
            tFeatures.ChiefComplaint,
            tFeatures.IsFrequent,
            tFeatures.HasAllergies)

        If tRS.%Next() {
            Set pResponse.PredictedESI = tRS.%Get("PredictedESI")
            Set pResponse.ProbESI1 = tRS.%Get("ProbESI1")
            Set pResponse.ProbESI2 = tRS.%Get("ProbESI2")
            Set pResponse.ProbESI3 = tRS.%Get("ProbESI3")
            Set pResponse.ProbESI4 = tRS.%Get("ProbESI4")
            Set pResponse.ProbESI5 = tRS.%Get("ProbESI5")

            // Calcular confianza como la probabilidad de la clase predicha
            Set tPredicted = pResponse.PredictedESI
            Set pResponse.Confidence = $Property(pResponse, "ProbESI" _ tPredicted)
        }

        // Paso 3: Calcular SHAP values para explicabilidad
        Set tSC = ..CalculateSHAP(tFeatures, pResponse)

        // Paso 4: Registrar en base de datos
        Set tInferenceMs = ($ZHorolog - tStartTime) * 1000
        Set pResponse.ModelVersion = ..ModelVersion
        Set pResponse.InferenceMs = tInferenceMs

        Set tSQL = "INSERT INTO Triage.Classification "
                 _ "(SessionUUID, PredictedESI, Confidence, "
                 _ "ProbESI1, ProbESI2, ProbESI3, ProbESI4, ProbESI5, "
                 _ "TopFeature1, TopFeature1SHAP, TopFeature2, TopFeature2SHAP, "
                 _ "TopFeature3, TopFeature3SHAP, ModelVersion, ModelType, InferenceMs) "
                 _ "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'XGBoost', ?)"

        Do ##class(%SQL.Statement).%ExecDirect(, tSQL,
            pRequest.SessionUUID,
            pResponse.PredictedESI,
            pResponse.Confidence,
            pResponse.ProbESI1, pResponse.ProbESI2,
            pResponse.ProbESI3, pResponse.ProbESI4, pResponse.ProbESI5,
            pResponse.TopFeature1, pResponse.TopFeature1SHAP,
            pResponse.TopFeature2, pResponse.TopFeature2SHAP,
            pResponse.TopFeature3, pResponse.TopFeature3SHAP,
            ..ModelVersion, tInferenceMs)

        $$$LOGINFO("Clasificacion ESI: " _ pResponse.PredictedESI
            _ " (confianza: " _ pResponse.Confidence _ ") en "
            _ tInferenceMs _ "ms")

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en clasificacion ESI: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Prepara las features de entrada para el modelo
Method PrepareFeatures(pRequest As Triage.Msg.ClassifyRequest) As %DynamicObject
{
    Set tFeatures = {}

    // Features de signos vitales
    If $IsObject(pRequest.VitalSigns) {
        Set tFeatures.HeartRate = pRequest.VitalSigns.HeartRate
        Set tFeatures.SystolicBP = pRequest.VitalSigns.SystolicBP
        Set tFeatures.DiastolicBP = pRequest.VitalSigns.DiastolicBP
        Set tFeatures.Temperature = pRequest.VitalSigns.Temperature
        Set tFeatures.SpO2 = pRequest.VitalSigns.SpO2
        Set tFeatures.RespiratoryRate = pRequest.VitalSigns.RespiratoryRate
        Set tFeatures.PainLevel = pRequest.VitalSigns.PainLevel
    }

    // Features del contexto del paciente
    If $IsObject(pRequest.PatientContext) {
        Set tFeatures.Age = ..CalculateAge(pRequest.PatientContext.DateOfBirth)
        Set tFeatures.Gender = pRequest.PatientContext.Gender
        Set tFeatures.IsFrequent = pRequest.PatientContext.IsFrequent
        Set tFeatures.HasAllergies = (pRequest.PatientContext.Allergies '= "")
    } Else {
        Set tFeatures.Age = 40
        Set tFeatures.Gender = "U"
        Set tFeatures.IsFrequent = 0
        Set tFeatures.HasAllergies = 0
    }

    // Chief complaint de los sintomas
    If $IsObject(pRequest.Symptoms) {
        Set tFeatures.ChiefComplaint = pRequest.Symptoms.ChiefComplaint
    } Else {
        Set tFeatures.ChiefComplaint = "No especificado"
    }

    Quit tFeatures
}

/// Calcula SHAP values para las top-3 features mas influyentes
Method CalculateSHAP(pFeatures As %DynamicObject, pResponse As Triage.Msg.ClassificationResult) As %Status
{
    Set tSC = $$$OK
    Try {
        // Usar Python Gateway para calcular SHAP
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tSHAP = tPython.CalculateSHAPValues(pFeatures.%ToJSON(), ..ModelName)

        // Parsear resultado (JSON array ordenado por |SHAP value|)
        Set tSHAPObj = ##class(%DynamicArray).%FromJSON(tSHAP)

        If (tSHAPObj.%Size() >= 1) {
            Set pResponse.TopFeature1 = tSHAPObj.%Get(0).feature
            Set pResponse.TopFeature1SHAP = tSHAPObj.%Get(0).value
        }
        If (tSHAPObj.%Size() >= 2) {
            Set pResponse.TopFeature2 = tSHAPObj.%Get(1).feature
            Set pResponse.TopFeature2SHAP = tSHAPObj.%Get(1).value
        }
        If (tSHAPObj.%Size() >= 3) {
            Set pResponse.TopFeature3 = tSHAPObj.%Get(2).feature
            Set pResponse.TopFeature3SHAP = tSHAPObj.%Get(2).value
        }
    } Catch ex {
        $$$LOGWARNING("Error calculando SHAP: " _ ex.DisplayString())
    }
    Quit tSC
}

/// Calcula la edad a partir de la fecha de nacimiento
Method CalculateAge(pDOB As %String) As %Integer
{
    Try {
        Set tDOB = $ZDateH(pDOB, 3)
        Set tToday = +$Horolog
        Quit (tToday - tDOB) \ 365
    } Catch {
        Quit 40
    }
}

}
