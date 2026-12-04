import Foundation
import Darwin
import CryptoKit

@main struct BootSessionStoreTests {
    static var checks=0
    static func check(_ value:@autoclosure()->Bool,_ name:String){checks+=1;if !value(){fatalError(name)}}
    static func rejects(_ name:String,_ action:() throws -> Void){do{try action();fatalError("accepted: "+name)}catch{checks+=1}}
    static func temporary() throws -> URL {
        let url=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("archer-boot-store-\(UUID())")
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return url
    }
    static func binding(_ id:UInt64=100)->BootDeviceBinding {BootDeviceBinding(registryID:id,transportEpoch:1,serviceInstance:UUID())}
    static func report(_ lease:PersistentBootLease,pending:Int=0,frames:Int=212,quiet:UInt64=250000,age:UInt64=10000,h2c:Int=0,restored:Bool=true)->BootBoundaryReport {
        BootBoundaryReport(lease:lease,awaitingCommit:true,coldVerified:true,firmwareFrames:frames,bbWrites:174,firmwareControl:0xc000022,bbControl:0x300007,windowsRestored:restored,quietMicroseconds:quiet,quietAgeAtDrainAcceptanceMicroseconds:age,discardedBuffers:0,pending:pending,cancellations:0,controlPending:false,h2cSubmissions:h2c)
    }
    static func dirtyBytes(_ root:URL)throws->Data {try Data(contentsOf:root.appendingPathComponent("boot-session.json"))}
    static func main() throws {
        if CommandLine.arguments.count==4 && CommandLine.arguments[1]=="--crash" {
            let root=URL(fileURLWithPath:CommandLine.arguments[2]),point=CommandLine.arguments[3]
            var armed=point.hasPrefix("prepare:")
            let label=point.replacingOccurrences(of:"prepare:",with:"").replacingOccurrences(of:"commit:",with:"")
            let s=try BootSessionStore(directory:root,checkpoint:{if armed && $0==label{_exit(77)}})
            let l=try s.prepare(binding:binding());armed=true;_ = try s.commit(report(l));_exit(78)
        }
        let root=try temporary();defer{try? FileManager.default.removeItem(at:root)}
        var store:BootSessionStore?=try BootSessionStore(directory:root)
        let empty=try store!.snapshot()
        check(empty.phase == .empty && empty.generation==0 && empty.binding==nil && empty.recordSHA256==nil,"empty snapshot is not a fabricated clean lease")
        check(empty.reserved==0 && empty.available==0 && !empty.hasActiveLease,"empty snapshot grants no sequence capacity")
        rejects("exclusive lock"){_ = try BootSessionStore(directory:root)}
        let device=binding(),lease=try store!.prepare(binding:device)
        let dirty=try dirtyBytes(root)
        let dirtySnapshot=try store!.snapshot()
        check(dirtySnapshot.phase == .dirty && dirtySnapshot.binding==device && dirtySnapshot.generation==1 && dirtySnapshot.hasActiveLease,"active DIRTY diagnostic")
        check(dirtySnapshot.reserved==2 && dirtySnapshot.available==254,"diagnostic ledger counts")
        check(dirtySnapshot.recordSHA256==SHA256.hash(data:dirty).map{String(format:"%02x",$0)}.joined(),"snapshot pins exact envelope bytes")
        check(try! dirtyBytes(root)==dirty,"snapshot does not write state")
        check(String(data:dirty,encoding:.utf8)!.contains("sha256"),"checksummed envelope")
        rejects("second admission"){_ = try store!.prepare(binding:device)}
        let foreign=PersistentBootLease(id:UUID(),binding:device,generation:lease.generation)
        rejects("foreign commit"){_ = try store!.commit(report(foreign))}
        let receipt=try store!.commit(report(lease));check(receipt.reserved==2&&receipt.available==254&&receipt.generation==2,"durable commit counts")
        let cleanSnapshot=try store!.snapshot()
        check(cleanSnapshot.phase == .cleanRecorded && cleanSnapshot.generation==2 && !cleanSnapshot.hasActiveLease,"CLEAN recorded without claiming remote ACK")
        rejects("duplicate commit"){_ = try store!.commit(report(lease))}
        let archives=try FileManager.default.contentsOfDirectory(atPath:root.path).filter{$0.hasPrefix("archive-")}
        check(archives.count==1,"dirty record archived")
        check(try! Data(contentsOf:root.appendingPathComponent(archives[0]))==dirty,"archive preserves exact bytes")
        store=nil;store=try BootSessionStore(directory:root)
        check(try! store!.snapshot()==cleanSnapshot,"restart preserves diagnostic but does not adopt lease")
        rejects("restart cannot replay commit"){_ = try store!.commit(report(lease))}
        rejects("same USB enumeration cannot restart boot"){_ = try store!.prepare(binding:binding(device.registryID))}
        let second=try store!.prepare(binding:binding(101));check(second.generation==3,"new physical binding advances generation")
        store=nil
        store=try BootSessionStore(directory:root)
        let restartedDirty=try store!.snapshot()
        check(restartedDirty.phase == .dirty && restartedDirty.generation==3 && !restartedDirty.hasActiveLease,"restarted DIRTY remains distinct from active lease")
        rejects("dirty restart blocks new binding"){_ = try store!.prepare(binding:binding(102))};store=nil
        // Every invalid boundary remains DIRTY and cannot be corrected into a later commit.
        for index in 0..<8 {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let s=try BootSessionStore(directory:dir),l=try s.prepare(binding:binding())
            let bad:BootBoundaryReport
            switch index {
            case 0:bad=report(l,pending:1)
            case 1:bad=report(l,frames:211)
            case 2:bad=report(l,quiet:249999)
            case 3:bad=report(l,age:10001)
            case 4:bad=report(l,h2c:1)
            case 5:bad=report(l,restored:false)
            case 6:bad=report(l,quiet:UInt64.max)
            default:bad=report(PersistentBootLease(id:l.id,binding:binding(),generation:l.generation))
            }
            rejects("invalid boundary \(index)"){_ = try s.commit(bad)}
            if index<7 {rejects("invalid boundary poisons lease"){_ = try s.commit(report(l))}}
        }
        // Interruption before admission never returns a lease. DIRTY visible after a rename blocks restart.
        let points=["state.beforeCreate","state.afterWrite","state.afterFullSync","state.beforeRename","state.afterRename","state.afterDirectorySync","state.afterMetadataFlush"]
        enum Injected:Error {case stop}
        for point in points {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let device=binding();var failed:BootSessionStore?=try BootSessionStore(directory:dir,checkpoint:{if $0==point{throw Injected.stop}})
            rejects("admission interruption \(point)"){_ = try failed!.prepare(binding:device)}
            rejects("no retry in poisoned instance"){_ = try failed!.prepare(binding:device)};failed=nil
            let reopened=try BootSessionStore(directory:dir)
            if FileManager.default.fileExists(atPath:dir.appendingPathComponent("boot-session.json").path) {
                rejects("persisted DIRTY blocks restart \(point)"){_ = try reopened.prepare(binding:binding(999))}
            }
        }
        let commitPoints=["archive.beforeCreate","archive.afterWrite","archive.afterFullSync","archive.afterDirectorySync"]+points
        for point in commitPoints {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            var armed=false;let device=binding()
            var failed:BootSessionStore?=try BootSessionStore(directory:dir,checkpoint:{if armed && $0==point{throw Injected.stop}})
            let lease=try failed!.prepare(binding:device);armed=true
            rejects("commit interruption \(point)"){_ = try failed!.commit(report(lease))}
            rejects("commit not replayed after failure"){_ = try failed!.commit(report(lease))};failed=nil
            let reopened=try BootSessionStore(directory:dir)
            rejects("restart has no active lease"){_ = try reopened.commit(report(lease))}
            rejects("same device cannot re-admit after uncertain commit"){_ = try reopened.prepare(binding:device)}
        }
        // Corrupt records, replaced locks, symlinks and hard links are never adopted.
        do {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            var s:BootSessionStore?=try BootSessionStore(directory:dir);_ = try s!.prepare(binding:binding());s=nil
            var bytes=try dirtyBytes(dir);bytes[bytes.count/2]^=1;try bytes.write(to:dir.appendingPathComponent("boot-session.json"))
            rejects("corrupt record"){_ = try BootSessionStore(directory:dir)}
        }
        for name in ["owner.lock","boot-session.json"] {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let target=dir.appendingPathComponent("target");try Data("preserved".utf8).write(to:target)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
            try FileManager.default.createSymbolicLink(atPath:dir.appendingPathComponent(name).path,withDestinationPath:target.path)
            rejects("symlink \(name)"){_ = try BootSessionStore(directory:dir)}
            check(try! Data(contentsOf:target)==Data("preserved".utf8),"symlink target unchanged")
        }
        do {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let s=try BootSessionStore(directory:dir)
            let lock=dir.appendingPathComponent("owner.lock");try FileManager.default.removeItem(at:lock);try Data().write(to:lock)
            rejects("diagnostic rejects replaced lock"){_ = try s.snapshot()}
            rejects("lock replacement"){_ = try s.prepare(binding:binding())}
        }
        do {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let s=try BootSessionStore(directory:dir);_ = try s.prepare(binding:binding())
            let original=try dirtyBytes(dir)
            try Data("invalid".utf8).write(to:dir.appendingPathComponent("boot-session.json"))
            rejects("diagnostic refuses externally modified state"){_ = try s.snapshot()}
            try original.write(to:dir.appendingPathComponent("boot-session.json"))
            rejects("diagnostic remains poisoned after replacement is restored"){_ = try s.snapshot()}
        }
        do {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:dir.path)
            rejects("directory permissions"){_ = try BootSessionStore(directory:dir)}
        }
        for name in ["owner.lock","boot-session.json"] {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let target=dir.appendingPathComponent("target");try Data("preserved".utf8).write(to:target)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
            check(link(target.path,dir.appendingPathComponent(name).path)==0,"hard link fixture")
            rejects("hard link \(name)"){_ = try BootSessionStore(directory:dir)}
        }
        do {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            check(mkfifo(dir.appendingPathComponent("boot-session.json").path,0o600)==0,"FIFO fixture")
            rejects("FIFO without blocking"){_ = try BootSessionStore(directory:dir)}
        }
        for point in ["prepare:state.afterDirectorySync","commit:state.afterRename"] {
            let dir=try temporary();defer{try? FileManager.default.removeItem(at:dir)}
            let child=Process();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);child.arguments=["--crash",dir.path,point]
            try child.run();child.waitUntilExit();check(child.terminationStatus==77,"child terminated at checkpoint")
            let reopened=try BootSessionStore(directory:dir)
            rejects("process death cannot re-admit same device"){_ = try reopened.prepare(binding:binding())}
        }
        print("Boot session store: \(checks) checks; durable DIRTY/CLEAN, lock, interruption, restart and filesystem rejection paths passed; temporary files only")
    }
}
