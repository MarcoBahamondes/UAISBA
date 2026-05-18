/// Business Service: Adaptador del Kiosco de Triage
/// Recibe eventos de presencia (sensor PIR) y frames de camara del kiosco fisico.
/// Inicia el flujo de triage enviando un mensaje al orquestador BPL.
Class Triage.BS.KioscoAdapter Extends Ens.BusinessService
{

Parameter ADAPTER = "Ens.InboundAdapter";

/// ID del kiosco fisico asignado a este servicio
Property KioscoID As %String;

/// Intervalo de polling del sensor de presencia (ms)
Property PollingInterval As %Integer [ InitialExpression = 500 ];

/// Umbral de deteccion de presencia (distancia en cm)
Property PresenceThreshold As %Integer [ InitialExpression = 80 ];

Parameter SETTINGS = "KioscoID:Basic,PollingInterval:Basic,PresenceThreshold:Basic";

/// Metodo principal: se ejecuta cuando el adaptador detecta actividad
Method OnProcessInput(pInput As %RegisteredObject, pOutput As %RegisteredObject) As %Status
{
    Set tSC = $$$OK
    Try {
        // Verificar si hay una persona frente al kiosco (sensor PIR)
        Set tPresence = ..CheckPresenceSensor()
        If 'tPresence {
            Quit
        }

        // Crear mensaje de inicio de triage
        Set tRequest = ##class(Triage.Msg.TriageStartRequest).%New()
        Set tRequest.KioscoID = ..KioscoID
        Set tRequest.Timestamp = $ZDateTime($Horolog, 3, 1)
        Set tRequest.EventType = "PRESENCE_DETECTED"

        // Capturar frame de la camara para identificacion facial
        Set tSC = ..CaptureFrame(.tFrame)
        If $$$ISERR(tSC) {
            $$$LOGWARNING("Error capturando frame de camara: " _ $System.Status.GetErrorText(tSC))
            Set tRequest.HasFrame = 0
        } Else {
            Set tRequest.HasFrame = 1
            Set tRequest.FrameData = tFrame
        }

        // Enviar al orquestador principal
        Set tSC = ..SendRequestAsync("Triage.BP.MainProcess", tRequest)
        $$$LOGINFO("Triage iniciado en kiosco " _ ..KioscoID)

    } Catch ex {
        Set tSC = ex.AsStatus()
        $$$LOGERROR("Error en KioscoAdapter: " _ ex.DisplayString())
    }

    Quit tSC
}

/// Verifica si el sensor PIR detecta presencia
Method CheckPresenceSensor() As %Boolean
{
    // Lectura del sensor GPIO via Python Gateway
    Set tDistance = ..GetSensorReading()
    Quit (tDistance <= ..PresenceThreshold)
}

/// Captura un frame de la camara HD del kiosco
Method CaptureFrame(Output pFrame As %Stream.GlobalBinary) As %Status
{
    Set tSC = $$$OK
    Try {
        Set pFrame = ##class(%Stream.GlobalBinary).%New()
        // Captura via OpenCV a traves del Python Gateway
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tImageBytes = tPython.CaptureFrame(..KioscoID)
        Do pFrame.Write(tImageBytes)
    } Catch ex {
        Set tSC = ex.AsStatus()
    }
    Quit tSC
}

/// Lee la distancia del sensor de proximidad
Method GetSensorReading() As %Integer
{
    // Interfaz con sensor ultrasonico HC-SR04 via GPIO
    Set tReading = 100  // Default: sin presencia
    Try {
        Set tPython = ##class(Triage.Util.PythonGateway).GetInstance()
        Set tReading = tPython.ReadProximitySensor(..KioscoID)
    } Catch ex {
        $$$LOGWARNING("Error leyendo sensor de proximidad: " _ ex.DisplayString())
    }
    Quit tReading
}

}
