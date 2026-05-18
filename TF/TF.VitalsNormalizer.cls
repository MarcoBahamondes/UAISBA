/// Data Transformation: Normalizacion de Signos Vitales
/// Normaliza los signos vitales crudos de los sensores IoT al formato
/// estandar requerido por el modelo de clasificacion ESI.
/// Incluye validacion de rangos y calculo de scores derivados.
Class Triage.TF.VitalsNormalizer Extends Ens.DataTransform
{

/// Transforma y normaliza signos vitales para el modelo ML
ClassMethod Transform(pInput As Triage.Msg.VitalSignsResponse, Output pOutput As Triage.Msg.NormalizedVitals) As %Status
{
    Set tSC = $$$OK
    Set pOutput = ##class(Triage.Msg.NormalizedVitals).%New()

    Try {
        // Copiar valores crudos
        Set pOutput.HeartRate = pInput.HeartRate
        Set pOutput.SystolicBP = pInput.SystolicBP
        Set pOutput.DiastolicBP = pInput.DiastolicBP
        Set pOutput.Temperature = pInput.Temperature
        Set pOutput.SpO2 = pInput.SpO2
        Set pOutput.RespiratoryRate = pInput.RespiratoryRate
        Set pOutput.PainLevel = pInput.PainLevel
        Set pOutput.GlasgowScore = pInput.GlasgowScore

        // === NORMALIZACION MIN-MAX para el modelo ===
        // Escalar cada vital a rango [0, 1] basado en rangos clinicos

        // FC: rango fisiologico 40-200 bpm
        Set pOutput.HeartRateNorm = ..MinMaxNormalize(pInput.HeartRate, 40, 200)

        // PA Sistolica: rango 60-220 mmHg
        Set pOutput.SystolicBPNorm = ..MinMaxNormalize(pInput.SystolicBP, 60, 220)

        // PA Diastolica: rango 30-140 mmHg
        Set pOutput.DiastolicBPNorm = ..MinMaxNormalize(pInput.DiastolicBP, 30, 140)

        // Temperatura: rango 34-42 Celsius
        Set pOutput.TemperatureNorm = ..MinMaxNormalize(pInput.Temperature, 34, 42)

        // SpO2: rango 70-100%
        Set pOutput.SpO2Norm = ..MinMaxNormalize(pInput.SpO2, 70, 100)

        // FR: rango 6-40 respiraciones/min
        Set pOutput.RespiratoryRateNorm = ..MinMaxNormalize(pInput.RespiratoryRate, 6, 40)

        // Dolor: ya esta en escala 0-10, normalizar a 0-1
        Set pOutput.PainLevelNorm = $Select(pInput.PainLevel '= "" : pInput.PainLevel / 10, 1 : 0)

        // Glasgow: rango 3-15 (invertir: 3=mas grave)
        If (pInput.GlasgowScore '= "") {
            Set pOutput.GlasgowNorm = 1 - ((pInput.GlasgowScore - 3) / 12)
        }

        // === FEATURES DERIVADOS ===

        // MAP (Mean Arterial Pressure)
        If (pInput.SystolicBP '= "") && (pInput.DiastolicBP '= "") {
            Set pOutput.MAP = pInput.DiastolicBP + ((pInput.SystolicBP - pInput.DiastolicBP) / 3)
        }

        // Shock Index (FC / PA Sistolica)
        If (pInput.HeartRate '= "") && (pInput.SystolicBP '= "") && (pInput.SystolicBP > 0) {
            Set pOutput.ShockIndex = pInput.HeartRate / pInput.SystolicBP
        }

        // Modified Early Warning Score (MEWS) simplificado
        Set pOutput.MEWSScore = ..CalculateMEWS(pInput)

        // Severity Score compuesto (0-100)
        Set pOutput.SeverityScore = ..CalculateSeverityScore(pOutput)

        // Flag de valores criticos
        Set pOutput.HasCriticalValues = ..HasCriticalValues(pInput)

        // Calidad de la captura
        Set pOutput.CaptureQuality = pInput.CaptureQuality
        Set pOutput.CompletionRate = ..CalculateCompletionRate(pInput)

    } Catch ex {
        Set tSC = ex.AsStatus()
    }

    Quit tSC
}

/// Normalizacion Min-Max a rango [0, 1]
ClassMethod MinMaxNormalize(pValue As %Numeric, pMin As %Numeric, pMax As %Numeric) As %Numeric
{
    If (pValue = "") { Quit 0.5 }  // Valor medio por defecto si falta
    If (pValue <= pMin) { Quit 0 }
    If (pValue >= pMax) { Quit 1 }
    Quit (pValue - pMin) / (pMax - pMin)
}

/// Calcula Modified Early Warning Score simplificado
ClassMethod CalculateMEWS(pVitals As Triage.Msg.VitalSignsResponse) As %Integer
{
    Set tScore = 0

    // FC
    If (pVitals.HeartRate '= "") {
        If (pVitals.HeartRate < 40) || (pVitals.HeartRate > 130) { Set tScore = tScore + 3 }
        ElseIf (pVitals.HeartRate < 50) || (pVitals.HeartRate > 110) { Set tScore = tScore + 2 }
        ElseIf (pVitals.HeartRate < 60) || (pVitals.HeartRate > 100) { Set tScore = tScore + 1 }
    }

    // PA Sistolica
    If (pVitals.SystolicBP '= "") {
        If (pVitals.SystolicBP < 70) || (pVitals.SystolicBP > 200) { Set tScore = tScore + 3 }
        ElseIf (pVitals.SystolicBP < 80) || (pVitals.SystolicBP > 180) { Set tScore = tScore + 2 }
        ElseIf (pVitals.SystolicBP < 100) { Set tScore = tScore + 1 }
    }

    // FR
    If (pVitals.RespiratoryRate '= "") {
        If (pVitals.RespiratoryRate < 8) || (pVitals.RespiratoryRate > 30) { Set tScore = tScore + 3 }
        ElseIf (pVitals.RespiratoryRate < 10) || (pVitals.RespiratoryRate > 25) { Set tScore = tScore + 2 }
        ElseIf (pVitals.RespiratoryRate < 12) || (pVitals.RespiratoryRate > 20) { Set tScore = tScore + 1 }
    }

    // Temperatura
    If (pVitals.Temperature '= "") {
        If (pVitals.Temperature < 35) || (pVitals.Temperature > 40) { Set tScore = tScore + 3 }
        ElseIf (pVitals.Temperature < 36) || (pVitals.Temperature > 39) { Set tScore = tScore + 2 }
        ElseIf (pVitals.Temperature > 38) { Set tScore = tScore + 1 }
    }

    // SpO2
    If (pVitals.SpO2 '= "") {
        If (pVitals.SpO2 < 85) { Set tScore = tScore + 3 }
        ElseIf (pVitals.SpO2 < 90) { Set tScore = tScore + 2 }
        ElseIf (pVitals.SpO2 < 95) { Set tScore = tScore + 1 }
    }

    Quit tScore
}

/// Calcula un score de severidad compuesto (0-100)
ClassMethod CalculateSeverityScore(pNormVitals As Triage.Msg.NormalizedVitals) As %Numeric
{
    Set tScore = 0
    Set tWeights = 0

    // Ponderaciones clinicas
    If (pNormVitals.SpO2Norm '= "") {
        Set tScore = tScore + ((1 - pNormVitals.SpO2Norm) * 25)  // SpO2 bajo = severo
        Set tWeights = tWeights + 25
    }
    If (pNormVitals.ShockIndex '= "") {
        Set tScore = tScore + ($Select(pNormVitals.ShockIndex > 0.9 : 20, pNormVitals.ShockIndex > 0.7 : 10, 1 : 0))
        Set tWeights = tWeights + 20
    }
    If (pNormVitals.PainLevelNorm '= "") {
        Set tScore = tScore + (pNormVitals.PainLevelNorm * 15)
        Set tWeights = tWeights + 15
    }
    If (pNormVitals.MEWSScore '= "") {
        Set tScore = tScore + ((pNormVitals.MEWSScore / 15) * 40)
        Set tWeights = tWeights + 40
    }

    If (tWeights = 0) { Quit 50 }  // Default medio si no hay datos
    Quit $Normalize((tScore / tWeights) * 100, 1)
}

/// Detecta si hay valores criticos que requieren atencion inmediata
ClassMethod HasCriticalValues(pVitals As Triage.Msg.VitalSignsResponse) As %Boolean
{
    // Criterios criticos ESI-1/2
    If (pVitals.SpO2 '= "") && (pVitals.SpO2 < 85) { Quit 1 }
    If (pVitals.SystolicBP '= "") && (pVitals.SystolicBP < 70) { Quit 1 }
    If (pVitals.HeartRate '= "") && ((pVitals.HeartRate < 35) || (pVitals.HeartRate > 170)) { Quit 1 }
    If (pVitals.Temperature '= "") && (pVitals.Temperature > 41) { Quit 1 }
    If (pVitals.GlasgowScore '= "") && (pVitals.GlasgowScore <= 8) { Quit 1 }
    Quit 0
}

/// Calcula el porcentaje de completitud de la captura
ClassMethod CalculateCompletionRate(pVitals As Triage.Msg.VitalSignsResponse) As %Numeric
{
    Set tTotal = 7  // FC, PAS, PAD, Temp, SpO2, FR, Dolor
    Set tPresent = 0
    If (pVitals.HeartRate '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.SystolicBP '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.DiastolicBP '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.Temperature '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.SpO2 '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.RespiratoryRate '= "") { Set tPresent = tPresent + 1 }
    If (pVitals.PainLevel '= "") { Set tPresent = tPresent + 1 }
    Quit $Normalize(tPresent / tTotal, 2)
}

}
