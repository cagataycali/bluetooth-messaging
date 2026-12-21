// macOS can stop advertising a connected peripheral. Match the same service
// as the scan, and pass only CoreBluetooth identifiers to the local process.
import CoreBluetooth
import Foundation
final class Mesh: NSObject, CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ m: CBCentralManager) {
        if m.state == .poweredOn {
            for p in m.retrieveConnectedPeripherals(withServices: [CBUUID(string: "deea7eb2-d4b1-4386-bfd9-ff5f948ebb5b")]) {
                print(p.identifier.uuidString)
            }
            exit(0)
        } else if m.state != .unknown && m.state != .resetting { exit(1) }
    }
}
let delegate = Mesh()
let manager = CBCentralManager(delegate: delegate, queue: nil)
RunLoop.main.run(until: Date().addingTimeInterval(6))
