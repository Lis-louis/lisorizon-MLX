import Foundation
import MacSensors
let sensors = MacSensorReader()
for _ in 0..<3 { print(sensors.read()); Thread.sleep(forTimeInterval: 1) }
