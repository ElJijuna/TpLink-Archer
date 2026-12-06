import Foundation
import IOKit

// Registry observations are host diagnostics, never a cold-profile certificate.
struct BootUSBDevice: Equatable {
    enum Mode: Equatable { case installer, wifi }
    let id: UInt64
    let interfaces: Set<UInt64>
    let mode: Mode
}
protocol BootUSBInventoryBackend {
    func devices() throws -> [BootUSBDevice]
}
enum BootUSBObservationError: Error { case registry(Int32), incomplete(String), invalidBaseline, invalidClock, ambiguous, staleSession }

struct IOKitBootUSBInventory: BootUSBInventoryBackend {
    func devices() throws -> [BootUSBDevice] {
        var result=[BootUSBDevice]()
        let root=IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else {throw BootUSBObservationError.incomplete("registry root unavailable")}
        defer{IOObjectRelease(root)}
        var iterator:io_iterator_t=0
        let status=IORegistryEntryCreateIterator(root,kIOServicePlane,IOOptionBits(kIORegistryIterateRecursively),&iterator)
        guard status==KERN_SUCCESS else {if iterator != 0{IOObjectRelease(iterator)};throw BootUSBObservationError.registry(status)}
        defer{IOObjectRelease(iterator)}
        while true {
                let device=IOIteratorNext(iterator);if device==0{break};defer{IOObjectRelease(device)}
                guard IOObjectConformsTo(device,"IOUSBHostDevice") != 0 else {continue}
                guard let vendor=IORegistryEntryCreateCFProperty(device,"idVendor" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber,
                      let product=IORegistryEntryCreateCFProperty(device,"idProduct" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber else {throw BootUSBObservationError.incomplete("USB identity properties unavailable")}
                let mode:BootUSBDevice.Mode
                if vendor.intValue==0x0bda && product.intValue==0x1a2b {mode = .installer}
                else if vendor.intValue==0x37ad && product.intValue==0x0104 {mode = .wifi}
                else {continue}
                var id:UInt64=0
                guard IORegistryEntryGetRegistryEntryID(device,&id)==KERN_SUCCESS,id>0 else {throw BootUSBObservationError.incomplete("device registry ID unavailable")}
                var children:io_iterator_t=0
                let childStatus=IORegistryEntryGetChildIterator(device,kIOServicePlane,&children)
                guard childStatus==KERN_SUCCESS else {if children != 0{IOObjectRelease(children)};throw BootUSBObservationError.registry(childStatus)}
                defer{IOObjectRelease(children)}
                var interfaces=Set<UInt64>()
                while true {
                    let child=IOIteratorNext(children);if child==0{break};defer{IOObjectRelease(child)}
                    if IOObjectConformsTo(child,"IOUSBHostInterface") != 0 {
                        var childID:UInt64=0
                        guard IORegistryEntryGetRegistryEntryID(child,&childID)==KERN_SUCCESS,childID>0 else {throw BootUSBObservationError.incomplete("interface registry ID unavailable")}
                        interfaces.insert(childID)
                    }
                }
                guard IOIteratorIsValid(children) != 0 else {throw BootUSBObservationError.incomplete("interface iterator invalidated")}
                result.append(BootUSBDevice(id:id,interfaces:interfaces,mode:mode))
        }
        guard IOIteratorIsValid(iterator) != 0 else {throw BootUSBObservationError.incomplete("device iterator invalidated")}
        guard Set(result.map{$0.id}).count==result.count else {throw BootUSBObservationError.incomplete("duplicate device ID")}
        return result
    }
}

// Must start while the prior interface is still observed. Failed/missing baseline
// cannot be reconstructed from a user's confirmation or a newly discovered ID.
// Every method is serialized; inventory failure invalidates the entire sequence.
final class BootUSBObservation {
    enum State: Equatable { case watchingPrior, absent, newInstaller, newWiFi, invalid }
    struct Snapshot: Equatable {
        let state:State
        let priorDeviceID:UInt64
        let candidate:BootUSBDevice?
        let observedAbsentNanoseconds:UInt64
    }
    private let backend:BootUSBInventoryBackend
    private let now:()->UInt64
    private let priorInterface:UInt64
    private let priorDevice:UInt64
    private let mutex=NSLock()
    private var state:State = .watchingPrior
    private var lastTime:UInt64
    private var absenceStart:UInt64?
    private var absenceDuration:UInt64=0
    private var candidate:BootUSBDevice?
    private static let minimumAbsence:UInt64=5_000_000_000
    // A long gap between polls cannot establish a closely sampled absence interval.
    private static let maximumPollGap:UInt64=1_000_000_000
    init(priorInterface:UInt64,backend:BootUSBInventoryBackend=IOKitBootUSBInventory(),now:@escaping ()->UInt64={DispatchTime.now().uptimeNanoseconds}) throws {
        self.backend=backend;self.now=now;self.priorInterface=priorInterface
        let devices=try backend.devices()
        guard priorInterface>0,devices.count==1,let device=devices.first,device.id>0,
              device.mode == .wifi,device.interfaces.contains(priorInterface) else {throw BootUSBObservationError.invalidBaseline}
        priorDevice=device.id;lastTime=now()
    }
    func poll() throws -> Snapshot {
        mutex.lock();defer{mutex.unlock()}
        return try pollLocked()
    }
    // Bracket a diagnostic query with fresh inventory, without accepting a
    // caller-constructed snapshot as evidence. No recovery capability is minted.
    func inspectWiFi<T>(priorInterface:UInt64,_ inspect:(BootUSBDevice)throws->T) throws -> T {
        mutex.lock();defer{mutex.unlock()}
        do {
            guard priorInterface==self.priorInterface else {throw BootUSBObservationError.invalidBaseline}
            let before=try pollLocked()
            guard before.state == .newWiFi,let device=before.candidate else {throw BootUSBObservationError.staleSession}
            let result=try inspect(device)
            let after=try pollLocked()
            guard after.state == .newWiFi,after.candidate==device else {throw BootUSBObservationError.staleSession}
            return result
        }catch{state = .invalid;candidate=nil;throw error}
    }
    private func pollLocked() throws -> Snapshot {
        guard state != .invalid else {throw BootUSBObservationError.invalidBaseline}
        do {
            let devices=try backend.devices(),time=now()
            guard time>=lastTime else {throw BootUSBObservationError.invalidClock}
            let gap=time-lastTime;lastTime=time
            guard devices.count<=1 else {throw BootUSBObservationError.ambiguous}
            if devices.isEmpty {
                if absenceStart==nil || gap>Self.maximumPollGap {absenceStart=time}
                absenceDuration=time-absenceStart!;candidate=nil;state = .absent
            }else if let device=devices.first {
                guard device.id>0 else {throw BootUSBObservationError.incomplete("zero candidate ID")}
                if device.id==priorDevice || device.interfaces.contains(priorInterface) {
                    guard state == .watchingPrior || state == .absent else {throw BootUSBObservationError.staleSession}
                    absenceStart=nil;absenceDuration=0;candidate=nil;state = .watchingPrior
                }else {
                    if state == .absent {
                        guard gap<=Self.maximumPollGap,absenceDuration>=Self.minimumAbsence else {throw BootUSBObservationError.staleSession}
                    }else {
                        // Installer-to-WiFi may enumerate with another device ID;
                        // disappearance must be observed first, never inferred here.
                        guard candidate==device else {throw BootUSBObservationError.staleSession}
                    }
                    candidate=device;state=device.mode == .installer ? .newInstaller:.newWiFi
                }
            }
            return Snapshot(state:state,priorDeviceID:priorDevice,candidate:candidate,observedAbsentNanoseconds:absenceDuration)
        }catch{state = .invalid;candidate=nil;throw error}
    }
}
