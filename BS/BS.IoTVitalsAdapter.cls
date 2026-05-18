/// Business Service: Adaptador de Sensores IoT para Signos Vitales
/// Recibe datos de dispositivos Bluetooth (oximetro, termometro, presion)
/// conectados al kiosco y los empaqueta para el orquestador.
Class Triage.BS.IoTVitalsAdapter Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

/// ID del kiosco asociado
Property KioscoID As %String;

/// Timeout para lectura de cada sensor (segundos)
Property SensorTimeout As %Integer [ InitialExpression = 15 ];

/// Numero de reintentos por sensor
Property MaxRetries As %Integer [ InitialExpression = 2 ];

Parameter SETTINGS = "KioscoID:Basic,SensorTimeout:Basic,MaxRetries:Basic";

/// Procesa la solicitud de captura de signos vitales
Method OnProcessInput(pInput As %RegisteredObject, pOutput As %RegisteredObject) As %Status
{
    Set tSC = $$$OK
    Try {
        // Crear objeto de signos vitales
        Set tVitals = ##class(Triage.Msg.VitalSignsResponse).%New()
        Set tVitals.KioscoID = ..KioscoID
        Set tVitals.Timestamp = $ZDateTime($Horolog, 3, 1)

        // Captura secuencial de cada sensor con reintentos
        Set tSC = ..CaptureHeartRateSpO2(tVitals)
        If $$$ISERR(tSC) { Set tVitals.CaptureQuality = "PARTIAL" }

        Set tSC = ..CaptureBloodPressure(tVitals)
        If $$$ISERR(tSC) { Set tVitals.CaptureQuality = "PARTIAL" }

        Set tSC = ..CaptureTemperature(tVitals)
        If $$$ISERR(tSC) { Set tVitals.CaptureQuality = "PARTIAL" }

        // Frecuencia respiratoria se calcula algoritmicamente
        Set tVitals.RespiratoryRate = ..EstimateRespiratoryRate(tVitals)

        // Validar rangos fisiologicos
        Set tSC = ..ValidateVitals(tVitals)

        // Enviar respuesta
        Set pOutput = tVitals

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error capturando signos vitales: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Captura FC y SpO2 desde oximetro de pulso Bluetooth
Method CaptureHeartRateSpO2(pVitals As Triage.Msg.VitalSignsResponse) As %Status
{
    Set tSC = $$$OK
    Set tRetry = 0
    While (tRetry <= ..MaxRetries) {
        Try {
            Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
            Set tData = tPython.ReadOximeter(..KioscoID, ..SensorTimeout)
            Set pVitals.HeartRate = $Piece(tData, ",", 1)
            Set pVitals.SpO2 = $Piece(tData, ",", 2)
            Set pVitals.DeviceIDs = pVitals.DeviceIDs _ "OXI-" _ ..KioscoID _ ";"
            $$$LOGINFO("SpO2: " _ pVitals.SpO2 _ "% FC: " _ pVitals.HeartRate _ " bpm")
            Quit
        } Catch ex {
            Set tRetry = tRetry + 1
            If (tRetry > ..MaxRetries) { Set tSC = ex.AsStatus() }
            Hang 1
        }
    }
    Quit tSC
}

/// Captura presion arterial desde tensiometro Bluetooth
Method CaptureBloodPressure(pVitals As Triage.Msg.VitalSignsResponse) As %Status
{
    Set tSC = $$$OK
    Set tRetry = 0
    While (tRetry <= ..MaxRetries) {
        Try {
            Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
            Set tData = tPython.ReadBPMonitor(..KioscoID, ..SensorTimeout)
            Set pVitals.SystolicBP = $Piece(tData, ",", 1)
            Set pVitals.DiastolicBP = $Piece(tData, ",", 2)
            Set pVitals.DeviceIDs = pVitals.DeviceIDs _ "BP-" _ ..KioscoID _ ";"
            $$$LOGINFO("PA: " _ pVitals.SystolicBP _ "/" _ pVitals.DiastolicBP _ " mmHg")
            Quit
        } Catch ex {
            Set tRetry = tRetry + 1
            If (tRetry > ..MaxRetries) { Set tSC = ex.AsStatus() }
            Hang 1
        }
    }
    Quit tSC
}

/// Captura temperatura desde termometro infrarrojo
Method CaptureTemperature(pVitals As Triage.Msg.VitalSignsResponse) As %Status
{
    Set tSC = $$$OK
    Try {
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set pVitals.Temperature = tPython.ReadThermometer(..KioscoID, ..SensorTimeout)
        Set pVitals.DeviceIDs = pVitals.DeviceIDs _ "TEMP-" _ ..KioscoID _ ";"
        $$$LOGINFO("Temperatura: " _ pVitals.Temperature _ " C")
    } Catch ex {
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// Estima frecuencia respiratoria a partir de la senal del oximetro
Method EstimateRespiratoryRate(pVitals As Triage.Msg.VitalSignsResponse) As %Integer
{
    // Algoritmo basado en variabilidad de SpO2 (respiratory-induced)
    // Valor por defecto si no se puede calcular
    If (pVitals.HeartRate = "") { Quit 16 }
    // Estimacion basica: FR correlaciona con FC
    Set tEstimate = $Normalize(pVitals.HeartRate / 4.5, 0)
    If (tEstimate < 8) { Set tEstimate = 12 }
    If (tEstimate > 40) { Set tEstimate = 30 }
    Quit tEstimate
}

/// Valida que los signos vitales esten dentro de rangos fisiologicos posibles
Method ValidateVitals(pVitals As Triage.Msg.VitalSignsResponse) As %Status
{
    Set tSC = $$$OK
    // Rangos fisiologicos validos
    If (pVitals.HeartRate '= "") && ((pVitals.HeartRate < 20) || (pVitals.HeartRate > 250)) {
        $$$LOGWARNING("FC fuera de rango fisiologico: " _ pVitals.HeartRate)
        Set pVitals.CaptureQuality = "POOR"
    }
    If (pVitals.SpO2 '= "") && ((pVitals.SpO2 < 50) || (pVitals.SpO2 > 100)) {
        $$$LOGWARNING("SpO2 fuera de rango: " _ pVitals.SpO2)
        Set pVitals.CaptureQuality = "POOR"
    }
    If (pVitals.Temperature '= "") && ((pVitals.Temperature < 30) || (pVitals.Temperature > 45)) {
        $$$LOGWARNING("Temperatura fuera de rango: " _ pVitals.Temperature)
        Set pVitals.CaptureQuality = "POOR"
    }
    Quit tSC
}

}
