import Foundation

private final class Inventory:BootUSBInventoryBackend {
    var entries=[BootUSBDevice(id:10,interfaces:[11],mode:.wifi)]
    var failed=false
    var calls=0
    func devices() throws -> [BootUSBDevice] {calls+=1;if failed{throw BootUSBObservationError.incomplete("injected")};return entries}
}
private final class Clock {var value:UInt64=0}
@main struct BootUSBObservationTests {
    static var checks=0
    static func check(_ value:Bool,_ label:String){checks+=1;precondition(value,label)}
    static func rejects(_ label:String,_ body:() throws -> Void){do{try body();fatalError("accepted "+label)}catch{checks+=1}}
    private static func observer(_ inventory:Inventory,_ clock:Clock) throws -> BootUSBObservation {
        try BootUSBObservation(priorInterface:11,backend:inventory,now:{clock.value})
    }
    private static func absence(_ inventory:Inventory,_ clock:Clock,_ observer:BootUSBObservation) throws {
        inventory.entries=[]
        for _ in 0...5 {clock.value+=1_000_000_000;let s=try observer.poll();check(s.state == .absent,"absence samples")}
    }
    static func main() throws {
        if CommandLine.arguments.dropFirst().elementsEqual(["--registry"]) {
            let devices:[BootUSBDevice]
            do {devices=try IOKitBootUSBInventory().devices()}catch{
                let bytes=try JSONSerialization.data(withJSONObject:["operation":"usb_registry_inventory","status":"unavailable","error":String(describing:error),"usb_requests":0],options:[.sortedKeys])
                print(String(decoding:bytes,as:UTF8.self));return
            }
            let values=devices.map{["registry_id":String($0.id),"interfaces":$0.interfaces.sorted().map{String($0)},"mode":$0.mode == .wifi ? "wifi":"installer"] as [String:Any]}
            let bytes=try JSONSerialization.data(withJSONObject:["operation":"usb_registry_inventory","devices":values,"cold_profile_verified":false,"usb_requests":0],options:[.sortedKeys])
            print(String(decoding:bytes,as:UTF8.self));return
        }
        for mode in [BootUSBDevice.Mode.wifi,.installer] {
            let i=Inventory(),c=Clock(),o=try observer(i,c)
            check(try o.poll().state == .watchingPrior,"prior observed")
            try absence(i,c,o)
            i.entries=[BootUSBDevice(id:20,interfaces:mode == .wifi ? [21]:[],mode:mode)];c.value+=1
            let s=try o.poll()
            check(s.state == (mode == .wifi ? .newWiFi:.newInstaller),"new mode after sampled absence")
            check(s.priorDeviceID==10 && s.candidate==i.entries.first,"binding preserved")
            check(s.observedAbsentNanoseconds==5_000_000_000,"absence span")
            check(try o.poll()==s,"stable candidate")
            i.entries=[BootUSBDevice(id:30,interfaces:[31],mode:.wifi)]
            rejects("unobserved candidate replacement"){_ = try o.poll()}
            rejects("invalid sequence stays invalid"){_ = try o.poll()}
        }
        for entries in [[],[BootUSBDevice(id:10,interfaces:[],mode:.installer)],
                        [BootUSBDevice(id:10,interfaces:[99],mode:.wifi)],
                        [BootUSBDevice(id:10,interfaces:[11],mode:.wifi),BootUSBDevice(id:20,interfaces:[21],mode:.wifi)]] {
            let i=Inventory(),c=Clock();i.entries=entries
            rejects("missing or ambiguous baseline"){_ = try observer(i,c)}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c)
            i.entries=[BootUSBDevice(id:20,interfaces:[21],mode:.wifi)]
            rejects("new ID without absence"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c)
            i.entries=[];_ = try o.poll();c.value=4_000_000_000;_ = try o.poll()
            i.entries=[BootUSBDevice(id:20,interfaces:[21],mode:.wifi)]
            rejects("long poll gap resets absence"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c);try absence(i,c,o)
            i.entries=[BootUSBDevice(id:20,interfaces:[21],mode:.wifi)];c.value+=1_000_000_001
            rejects("stale last absence"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c);try absence(i,c,o)
            i.entries=[BootUSBDevice(id:20,interfaces:[11],mode:.wifi)]
            check(try o.poll().state == .watchingPrior,"old interface invalidates absence despite new device ID")
            i.entries=[BootUSBDevice(id:30,interfaces:[31],mode:.wifi)]
            rejects("old session reset removes eligibility"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c);c.value=10;_ = try o.poll();c.value=9
            rejects("clock regression"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c);i.failed=true
            rejects("inventory error is not absence"){_ = try o.poll()};i.failed=false
            rejects("inventory error requires new baseline"){_ = try o.poll()}
        }
        do {
            let i=Inventory(),c=Clock(),o=try observer(i,c)
            i.entries.append(BootUSBDevice(id:20,interfaces:[21],mode:.wifi))
            rejects("multiple devices"){_ = try o.poll()}
        }
        print("Boot USB observation: \(checks) checks; sampled absence, new enumeration, stale/error/ambiguous rejection; simulated inventory only")
    }
}
