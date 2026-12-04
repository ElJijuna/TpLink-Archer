import Foundation
import CryptoKit
import Darwin

// Host-side persistence only. The future authenticated DriverKit channel must
// supply the actual device binding and boundary report. This is not attestation.
struct BootDeviceBinding: Codable, Equatable {
    let registryID: UInt64
    let transportEpoch: UInt64
    let serviceInstance: UUID
}
struct PersistentBootLease: Equatable {
    let id: UUID
    let binding: BootDeviceBinding
    let generation: UInt64
}
final class PersistentBootAdmission {
    let lease:PersistentBootLease
    let connectionNonce:Data
    let recordDigest:Data
    private let mutex=NSLock()
    private var consumed=false
    func consume() throws {mutex.lock();defer{mutex.unlock()};guard !consumed else {throw BootStoreError.wrongLease};consumed=true}
    fileprivate init(lease:PersistentBootLease,connectionNonce:Data,recordDigest:Data){
        self.lease=lease;self.connectionNonce=connectionNonce;self.recordDigest=recordDigest
    }
}
final class PersistentBootCommit {
    let lease: PersistentBootLease
    let generation: UInt64
    let reserved: Int
    let available: Int
    let recordSHA256: String
    let connectionNonce:Data?
    private let mutex=NSLock()
    private var consumed=false
    func consume() throws {mutex.lock();defer{mutex.unlock()};guard !consumed else {throw BootStoreError.wrongLease};consumed=true}
    fileprivate init(lease:PersistentBootLease,generation:UInt64,reserved:Int,available:Int,recordSHA256:String,connectionNonce:Data?){
        self.lease=lease;self.generation=generation;self.reserved=reserved;self.available=available;self.recordSHA256=recordSHA256;self.connectionNonce=connectionNonce
    }
}
struct BootBoundaryReport {
    let lease: PersistentBootLease
    let awaitingCommit: Bool
    let coldVerified: Bool
    let firmwareFrames: Int
    let bbWrites: Int
    let firmwareControl: UInt32
    let bbControl: UInt32
    let windowsRestored: Bool
    let quietMicroseconds: UInt64
    let quietAgeAtDrainAcceptanceMicroseconds: UInt64
    let discardedBuffers: Int
    let pending: Int
    let cancellations: Int
    let controlPending: Bool
    let h2cSubmissions: Int
}
enum BootStoreError: Error {
    case system(String, Int32), invalidDirectory, invalidFile, corrupted, blocked
    case busy, poisoned, wrongLease, invalidBoundary, generationExhausted, closed
}
// Diagnostic evidence only: CLEAN describes the durable host record, not a
// confirmed remote commit. A snapshot never authorizes USB access or recovery.
struct BootSessionSnapshot: Equatable {
    enum Phase: Equatable { case empty, dirty, cleanRecorded }
    let phase: Phase
    let generation: UInt64
    let binding: BootDeviceBinding?
    let reserved: Int
    let available: Int
    let recordSHA256: String?
    let hasActiveLease: Bool
}
private struct BootDiskRecord: Codable {
    let schema: Int
    let generation: UInt64
    let phase: String
    let leaseID: UUID
    let binding: BootDeviceBinding
    let ledger: Data
    let previousSHA256: String?
    let connectionNonce: Data?
}
private struct BootDiskEnvelope: Codable {
    let payload: Data
    let sha256: String
}

final class BootSessionStore {
    private let directory: URL
    private var directoryFD: Int32 = -1
    private var lockFD: Int32 = -1
    private var directoryIdentity = stat()
    private let mutex = NSLock()
    private var record: BootDiskRecord?
    private var recordBytes: Data?
    private var active: PersistentBootLease?
    private var admissionMinted=false
    private var poisoned = false
    private let checkpoint: (String) throws -> Void
    private static let stateName = "boot-session.json"
    private static let ledgerHeader = Data([65,82,67,72,83,69,81,1])
    private static var initialLedger: Data { ledgerHeader + Data([1,1]) + Data(repeating:0,count:254) }
    private static func hash(_ data: Data) -> String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    private static func encoder() -> JSONEncoder { let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys];return encoder }

    // The caller provisions an owner-only directory. Merely launching the app
    // neither opens this store nor creates a boot session.
    init(directory: URL, checkpoint: @escaping (String) throws -> Void = {_ in}) throws {
        self.directory=directory;self.checkpoint=checkpoint
        directoryFD=Darwin.open(directory.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard directoryFD >= 0 else {throw BootStoreError.system("open directory",errno)}
        do {
            guard fstat(directoryFD,&directoryIdentity)==0,
                  directoryIdentity.st_mode & S_IFMT == S_IFDIR,
                  directoryIdentity.st_uid == geteuid(),directoryIdentity.st_mode & 0o077 == 0 else {throw BootStoreError.invalidDirectory}
            lockFD=openat(directoryFD,"owner.lock",O_RDWR|O_CREAT|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC,0o600)
            guard lockFD >= 0 else {throw BootStoreError.system("open lock",errno)}
            try validateFile(lockFD)
            guard flock(lockFD,LOCK_EX|LOCK_NB)==0 else {throw BootStoreError.busy}
            if let bytes=try readFile(Self.stateName) {
                let envelope=try JSONDecoder().decode(BootDiskEnvelope.self,from:bytes)
                guard envelope.sha256==Self.hash(envelope.payload) else {throw BootStoreError.corrupted}
                let value=try JSONDecoder().decode(BootDiskRecord.self,from:envelope.payload)
                try validate(value);record=value;recordBytes=bytes
            }
        } catch { if lockFD >= 0 {Darwin.close(lockFD);lockFD = -1};Darwin.close(directoryFD);directoryFD = -1;throw error }
    }
    deinit { if lockFD >= 0 {Darwin.close(lockFD)};if directoryFD >= 0 {Darwin.close(directoryFD)} }
    private func validateFile(_ fd: Int32) throws {
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid==geteuid(),info.st_nlink==1,info.st_mode & 0o077 == 0 else {throw BootStoreError.invalidFile}
    }
    private func validate(_ value: BootDiskRecord) throws {
        guard value.schema==1,value.generation>0,["DIRTY","CLEAN"].contains(value.phase),
              value.binding.registryID>0,value.binding.transportEpoch>0,
              value.ledger.count==264,value.ledger.prefix(8)==Self.ledgerHeader,
              value.ledger.dropFirst(8).allSatisfy({$0==0 || $0==1}),
              value.ledger[8]==1,value.ledger[9]==1 else {throw BootStoreError.corrupted}
        if let nonce=value.connectionNonce {guard nonce.count==16,nonce.contains(where:{$0 != 0}) else {throw BootStoreError.corrupted}}
        // This boot-only store cannot claim a used network session is reusable.
        if value.phase=="CLEAN",value.ledger != Self.initialLedger {throw BootStoreError.corrupted}
    }
    private func readFile(_ name: String) throws -> Data? {
        let fd=openat(directoryFD,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        if fd<0 {if errno==ENOENT{return nil};throw BootStoreError.system("open record",errno)}
        defer {Darwin.close(fd)};try validateFile(fd)
        var info=stat();guard fstat(fd,&info)==0,info.st_size>0,info.st_size<=65536 else {throw BootStoreError.corrupted}
        var bytes=Data(count:Int(info.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            var at=0
            while at<buffer.count {
                let n=Darwin.read(fd,buffer.baseAddress!.advanced(by:at),buffer.count-at)
                if n<0 && errno==EINTR {continue}
                guard n>0 else {throw BootStoreError.system("read record",n<0 ? errno:EIO)};at+=n
            }
        }
        var extra:UInt8=0;guard Darwin.read(fd,&extra,1)==0 else {throw BootStoreError.corrupted}
        return bytes
    }
    private func ready() throws {
        guard !poisoned else {throw BootStoreError.poisoned}
        guard directoryFD>=0 && lockFD>=0 else {throw BootStoreError.closed}
        var current=stat()
        guard lstat(directory.path,&current)==0,current.st_dev==directoryIdentity.st_dev,
              current.st_ino==directoryIdentity.st_ino,current.st_mode & S_IFMT == S_IFDIR,
              current.st_uid==geteuid(),current.st_mode & 0o077 == 0 else {throw BootStoreError.invalidDirectory}
        // Do not silently adopt a replacement lock or record under our held fd.
        var held=stat(),named=stat()
        guard fstat(lockFD,&held)==0,fstatat(directoryFD,"owner.lock",&named,AT_SYMLINK_NOFOLLOW)==0,
              held.st_dev==named.st_dev,held.st_ino==named.st_ino,held.st_nlink==1 else {throw BootStoreError.invalidFile}
        guard try readFile(Self.stateName)==recordBytes else {throw BootStoreError.corrupted}
    }
    private func ensureReady() throws {
        do {try ready()} catch {poisoned=true;throw error}
    }
    private func encoded(_ value: BootDiskRecord) throws -> Data {
        let payload=try Self.encoder().encode(value)
        return try Self.encoder().encode(BootDiskEnvelope(payload:payload,sha256:Self.hash(payload)))
    }
    private func writeAll(_ bytes: Data,_ fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            var at=0
            while at<buffer.count {
                let n=Darwin.write(fd,buffer.baseAddress!.advanced(by:at),buffer.count-at)
                if n<0 && errno==EINTR {continue}
                guard n>0 else {throw BootStoreError.system("write",n<0 ? errno:EIO)};at+=n
            }
        }
    }
    private func durableFile(_ name: String,_ bytes: Data,_ label: String) throws {
        try checkpoint(label+".beforeCreate")
        let fd=openat(directoryFD,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else {throw BootStoreError.system("create",errno)}
        defer {Darwin.close(fd)}
        try writeAll(bytes,fd);try checkpoint(label+".afterWrite")
        guard fcntl(fd,F_FULLFSYNC)==0 else {throw BootStoreError.system("full sync",errno)}
        try checkpoint(label+".afterFullSync")
    }
    private func persist(_ value: BootDiskRecord) throws {
        let bytes=try encoded(value)
        if let previous=recordBytes {
            let archive="archive-\(record!.generation)-\(UUID().uuidString).json"
            try durableFile(archive,previous,"archive")
            guard fsync(directoryFD)==0 else {throw BootStoreError.system("sync archive directory",errno)}
            try checkpoint("archive.afterDirectorySync")
        }
        let temporary="pending-\(UUID().uuidString).json"
        try durableFile(temporary,bytes,"state")
        try checkpoint("state.beforeRename")
        guard renameat(directoryFD,temporary,directoryFD,Self.stateName)==0 else {throw BootStoreError.system("rename",errno)}
        try checkpoint("state.afterRename")
        guard fsync(directoryFD)==0 else {throw BootStoreError.system("sync state directory",errno)}
        try checkpoint("state.afterDirectorySync")
        let installed=openat(directoryFD,Self.stateName,O_RDWR|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard installed>=0 else {throw BootStoreError.system("open installed record",errno)}
        defer {Darwin.close(installed)};try validateFile(installed)
        guard fcntl(installed,F_FULLFSYNC)==0 else {throw BootStoreError.system("flush installed metadata",errno)}
        try checkpoint("state.afterMetadataFlush")
        record=value;recordBytes=bytes
    }
    func snapshot() throws -> BootSessionSnapshot {
        mutex.lock();defer{mutex.unlock()};try ensureReady()
        guard let value=record,let bytes=recordBytes else {
            return BootSessionSnapshot(phase:.empty,generation:0,binding:nil,reserved:0,available:0,recordSHA256:nil,hasActiveLease:false)
        }
        let reserved=value.ledger.dropFirst(8).filter{$0==1}.count
        return BootSessionSnapshot(phase:value.phase=="DIRTY" ? .dirty:.cleanRecorded,
            generation:value.generation,binding:value.binding,reserved:reserved,available:256-reserved,
            recordSHA256:Self.hash(bytes),hasActiveLease:active != nil)
    }
    func prepare(binding: BootDeviceBinding, connectionNonce: Data? = nil) throws -> PersistentBootLease {
        mutex.lock();defer{mutex.unlock()};try ensureReady()
        guard active==nil,binding.registryID>0,binding.transportEpoch>0 else {throw BootStoreError.blocked}
        if let nonce=connectionNonce {guard nonce.count==16,nonce.contains(where:{$0 != 0}) else {throw BootStoreError.blocked}}
        if let prior=record {
            guard prior.phase=="CLEAN",prior.binding.registryID != binding.registryID,
                  prior.binding.serviceInstance != binding.serviceInstance else {throw BootStoreError.blocked}
        }
        guard (record?.generation ?? 0)<UInt64.max else {throw BootStoreError.generationExhausted}
        let lease=PersistentBootLease(id:UUID(),binding:binding,generation:(record?.generation ?? 0)+1)
        let value=BootDiskRecord(schema:1,generation:lease.generation,phase:"DIRTY",leaseID:lease.id,binding:binding,
                                ledger:record?.ledger ?? Self.initialLedger,previousSHA256:recordBytes.map(Self.hash),connectionNonce:connectionNonce)
        do {try persist(value)} catch {poisoned=true;throw error}
        active=lease;admissionMinted=false;return lease // Only after DIRTY and directory metadata are durable.
    }
    func admission(for lease:PersistentBootLease,connectionNonce:Data) throws -> PersistentBootAdmission {
        mutex.lock();defer{mutex.unlock()};try ensureReady()
        guard !admissionMinted,active==lease,record?.phase=="DIRTY",record?.generation==lease.generation,
              record?.leaseID==lease.id,record?.binding==lease.binding,
              connectionNonce.count==16,connectionNonce.contains(where:{$0 != 0}),
              record?.connectionNonce==connectionNonce,let bytes=recordBytes else {throw BootStoreError.wrongLease}
        admissionMinted=true
        return PersistentBootAdmission(lease:lease,connectionNonce:connectionNonce,recordDigest:Data(SHA256.hash(data:bytes)))
    }
    func commit(_ report: BootBoundaryReport) throws -> PersistentBootCommit {
        mutex.lock();defer{mutex.unlock()};try ensureReady()
        guard let lease=active,lease==report.lease,record?.phase=="DIRTY",
              record?.generation==lease.generation,record?.leaseID==lease.id else {throw BootStoreError.wrongLease}
        guard report.awaitingCommit,report.coldVerified,report.firmwareFrames==212,report.bbWrites==174,
              report.firmwareControl & 0xc00003f == 0xc000022,report.bbControl & 0x300007 == 0x300007,
              report.windowsRestored,report.quietMicroseconds>=250000,report.quietMicroseconds<=3000000,report.quietAgeAtDrainAcceptanceMicroseconds<=10000,
              (0...1024).contains(report.discardedBuffers),report.pending==0,report.cancellations==0,
              !report.controlPending,report.h2cSubmissions==0 else {poisoned=true;throw BootStoreError.invalidBoundary}
        guard lease.generation<UInt64.max else {throw BootStoreError.generationExhausted}
        let value=BootDiskRecord(schema:1,generation:lease.generation+1,phase:"CLEAN",leaseID:lease.id,binding:lease.binding,
                                ledger:Self.initialLedger,previousSHA256:recordBytes.map(Self.hash),connectionNonce:record?.connectionNonce)
        do {try persist(value)} catch {poisoned=true;throw error}
        active=nil
        return PersistentBootCommit(lease:lease,generation:value.generation,reserved:2,available:254,recordSHA256:Self.hash(recordBytes!),connectionNonce:record?.connectionNonce)
    }
}
