import Foundation
import IOKit

struct BootServiceIdentity:Equatable {
    let serviceRegistryID:UInt64
    let interfaceRegistryID:UInt64
    let userClass:String
    let serverName:String
    let codeHash:Data
    let networkService:Bool
    let usbInterface:Bool
}
// Pins must come from validated, signed release artifacts. Never populate them
// from the service being discovered. No signed release is provisioned yet.
struct BootDriverPins {
    let hashes:Set<Data>
    static let compiled=BootDriverPins(hashes:[])
    var configured:Bool {!hashes.isEmpty && hashes.allSatisfy{$0.count==20 && $0.contains(where:{$0 != 0})}}
    func accepts(_ identity:BootServiceIdentity)->Bool {
        configured && identity.serviceRegistryID>0 && identity.interfaceRegistryID>0 &&
        identity.userClass=="ArcherUSB" && identity.serverName=="local.archer.control.driver" &&
        identity.networkService && identity.usbInterface && hashes.contains(identity.codeHash)
    }
    static func decodeHash(_ value:Any) throws -> Data {
        if let bytes=value as? Data,bytes.count==20{return bytes}
        guard let text=value as? String,text.utf8.count==40 else {throw BootConnectionError.identity}
        let chars=Array(text.utf8);var bytes=Data()
        func hex(_ c:UInt8)->UInt8? {switch c {case 48...57:return c-48;case 65...70:return c-55;case 97...102:return c-87;default:return nil}}
        for i in stride(from:0,to:40,by:2){guard let a=hex(chars[i]),let b=hex(chars[i+1]) else {throw BootConnectionError.identity};bytes.append(a<<4|b)}
        return bytes
    }
}
enum BootConnectionError:Error {case unconfigured,identity,closed,system(String,Int32),badOutput,unsupported}
struct BootOpenResult {let status:Int32;let connection:UInt32}
struct BootCallResult {let status:Int32;let bytes:Data;let actual:Int}
protocol BootMetadataBackend:AnyObject {
    func retainService(_ service:UInt32) throws
    func releaseService(_ service:UInt32)
    func identity(_ service:UInt32) throws -> BootServiceIdentity
    func open(_ service:UInt32)->BootOpenResult
    // IOServiceClose consumes the connection right even when its RPC fails.
    func close(_ connection:UInt32)->Int32
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult
}

final class IOKitBootMetadataBackend:BootMetadataBackend {
    func retainService(_ service:UInt32) throws {let result=IOObjectRetain(service);guard result==KERN_SUCCESS else {throw BootConnectionError.system("retain",result)}}
    func releaseService(_ service:UInt32){IOObjectRelease(service)}
    private func property(_ entry:UInt32,_ name:String) throws -> Any {
        guard let value=IORegistryEntryCreateCFProperty(entry,name as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() else {throw BootConnectionError.identity};return value
    }
    func identity(_ service:UInt32) throws -> BootServiceIdentity {
        var serviceID:UInt64=0,parent:io_registry_entry_t=0,parentID:UInt64=0
        guard IORegistryEntryGetRegistryEntryID(service,&serviceID)==KERN_SUCCESS else {throw BootConnectionError.identity}
        let found=IORegistryEntryGetParentEntry(service,kIOServicePlane,&parent)
        guard found==KERN_SUCCESS,parent != 0 else {if parent != 0{IOObjectRelease(parent)};throw BootConnectionError.identity}
        defer{IOObjectRelease(parent)}
        guard IORegistryEntryGetRegistryEntryID(parent,&parentID)==KERN_SUCCESS,
              let userClass=try property(service,"IOUserClass") as? String,
              let serverName=try property(service,"IOUserServerName") as? String else {throw BootConnectionError.identity}
        // Require the hash on this exact service; do not trust a neighboring driver.
        let codeHash=try BootDriverPins.decodeHash(property(service,"IOUserServerCDHash"))
        return BootServiceIdentity(serviceRegistryID:serviceID,interfaceRegistryID:parentID,userClass:userClass,serverName:serverName,codeHash:codeHash,
                                   networkService:IOObjectConformsTo(service,"IOUserNetworkEthernet") != 0,
                                   usbInterface:IOObjectConformsTo(parent,"IOUSBHostInterface") != 0)
    }
    func open(_ service:UInt32)->BootOpenResult {
        var connection:io_connect_t=0
        let status=IOServiceOpen(service,mach_task_self_,1,&connection)
        return BootOpenResult(status:status,connection:connection)
    }
    func close(_ connection:UInt32)->Int32 {IOServiceClose(connection)}
    func call(_ connection:UInt32,selector:UInt32,input:Data)->BootCallResult {
        // This backend cannot forward arbitrary external methods, even in-process.
        guard selector<=1 else {return BootCallResult(status:kIOReturnUnsupported,bytes:Data(),actual:0)}
        guard connection != 0 else {return BootCallResult(status:kIOReturnNotOpen,bytes:Data(),actual:0)}
        if selector==0 {
            guard input.isEmpty else {return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        }else{
            guard let frame=try? BootIPCFrame.decode(input),frame.kind == .status else {return BootCallResult(status:kIOReturnBadArgument,bytes:Data(),actual:0)}
        }
        var output=Data(count:BootIPCFrame.byteCount),actual=BootIPCFrame.byteCount
        let status=output.withUnsafeMutableBytes { out in input.withUnsafeBytes { source in
            IOConnectCallStructMethod(connection,selector,input.isEmpty ? nil:source.baseAddress,input.count,out.baseAddress,&actual)
        }}
        // Preserve reported size but never slice outside the bounded allocation.
        return BootCallResult(status:status,bytes:status==0 && actual==output.count ? output:Data(),actual:actual)
    }
}

final class BootMetadataConnection {
    private let backend:BootMetadataBackend
    private let pins:BootDriverPins
    private let now:()->UInt64
    private var service:UInt32=0,connection:UInt32=0
    private var expected:BootServiceIdentity?
    private var peer:BootMetadataPeer?
    private let mutex=NSLock()
    private var lastCloseError:Int32=0
    var closeError:Int32 {mutex.lock();defer{mutex.unlock()};return lastCloseError}
    init(service:UInt32,backend:BootMetadataBackend=IOKitBootMetadataBackend(),pins:BootDriverPins = .compiled,now:@escaping ()->UInt64={DispatchTime.now().uptimeNanoseconds}) throws {
        self.backend=backend;self.pins=pins;self.now=now
        // The current build rejects before any IOKit operation.
        guard pins.configured else {throw BootConnectionError.unconfigured}
        guard service != 0 else {throw BootConnectionError.identity}
        try backend.retainService(service);self.service=service
        do {
            let identity=try backend.identity(service);guard pins.accepts(identity) else {throw BootConnectionError.identity}
            expected=identity
            let opened=backend.open(service);connection=opened.connection
            guard opened.status==0,connection != 0 else {throw BootConnectionError.system("open",opened.status)}
            try checkIdentity()
            let result=backend.call(connection,selector:0,input:Data())
            let bytes=try checked(result);let peer=try BootMetadataPeer(helloBytes:bytes)
            guard try peer.hello.deviceBinding().registryID==identity.interfaceRegistryID else {throw BootConnectionError.identity}
            self.peer=peer;try checkIdentity()
        }catch{invalidate();throw error}
    }
    deinit {invalidate()}
    private func checkIdentity() throws {
        guard let expected=expected else {throw BootConnectionError.closed}
        let current=try backend.identity(service)
        guard current==expected,pins.accepts(current) else {throw BootConnectionError.identity}
    }
    private func checked(_ result:BootCallResult) throws -> Data {
        guard result.status==0 else {throw BootConnectionError.system("method",result.status)}
        guard result.actual==BootIPCFrame.byteCount,result.bytes.count==result.actual else {throw BootConnectionError.badOutput}
        return result.bytes
    }
    private func invalidate(){
        peer=nil;expected=nil
        if connection != 0 {let right=connection;connection=0;let result=backend.close(right);if lastCloseError==0{lastCloseError=result}}
        if service != 0 {let held=service;service=0;backend.releaseService(held)}
    }
    func close(){mutex.lock();defer{mutex.unlock()};invalidate()}
    func identityStatus() throws -> BootDeviceBinding {
        mutex.lock();defer{mutex.unlock()}
        guard connection != 0,let peer=peer else {throw BootConnectionError.closed}
        do {
            try checkIdentity();let request=try peer.statusRequest()
            let result=backend.call(connection,selector:1,input:request)
            try peer.acceptStatus(checked(result));try checkIdentity()
            return try peer.hello.deviceBinding()
        }catch{invalidate();throw error}
    }
    // Blocking fixed-register query: caller must use a worker, never the UI queue.
    // Its result is diagnostic only and cannot mint a persistent recovery receipt.
    func observeBootControls() throws -> BootControlsObservation {
        mutex.lock();defer{mutex.unlock()}
        guard connection != 0,let peer=peer else {throw BootConnectionError.closed}
        guard let observation=backend as? BootObservationBackend,observation.observationAvailable else {throw BootConnectionError.unsupported}
        do {
            let started=now()
            try checkIdentity();let request=try peer.statusRequest()
            let result=observation.call(connection,selector:6,input:request)
            guard result.status==0 else {throw BootConnectionError.system("observation",result.status)}
            guard result.actual==BootControlsObservation.byteCount,result.bytes.count==result.actual else {throw BootConnectionError.badOutput}
            let report=try BootControlsObservation.decode(result.bytes)
            guard try report.identity.encoded()==request else {throw BootIPCError.wrongSession}
            try peer.acceptStatus(report.identity.encoded());try checkIdentity()
            let finished=now()
            guard finished>=started,finished-started<=2_000_000_000 else {throw BootConnectionError.badOutput}
            return report
        }catch{invalidate();throw error}
    }
}

// Construction is restricted to an admission minted by the durable store.
// This type encodes a future request; the metadata backend cannot send it.
struct BootPreparedRequest {
    let bytes:Data
    init(admission:PersistentBootAdmission,hello:BootIPCFrame,request:UInt64) throws {
        guard hello.kind == .hello,request>0,try hello.deviceBinding()==admission.lease.binding,
              hello.nonce==admission.connectionNonce else {throw BootIPCError.wrongSession}
        var frame=hello;frame.kind = .prepare;frame.request=request
        var id=admission.lease.id.uuid
        frame.lease=withUnsafeBytes(of:&id){Data($0)};frame.generation=admission.lease.generation
        frame.digest=admission.recordDigest;let encoded=try frame.encoded()
        try admission.consume();bytes=encoded
    }
}
