import Foundation

private final class FakeActivator:DriverActivationSubmitting {
    var callbacks=[(DriverActivationEvent)->Void]()
    func activate(_ event:@escaping(DriverActivationEvent)->Void){callbacks.append(event)}
}
private final class InstallCheck {
    private let lock=NSLock();private var allowed=true
    func set(_ v:Bool){lock.lock();allowed=v;lock.unlock()}
    func inspect(_ url:URL)->DriverInstallReport{lock.lock();defer{lock.unlock()};return DriverInstallReport(issues:allowed ? []:["Falta perfil"])}
}
@main struct DriverInstallationTests {
    static var checks=0
    static func check(_ v:Bool,_ label:String){checks+=1;precondition(v,label)}
    static func pump(_ condition:()->Bool){let end=Date().addingTimeInterval(5);while !condition() && Date()<end{RunLoop.current.run(until:Date().addingTimeInterval(0.01))};check(condition(),"main-queue validation completed")}
    static func main() throws {
        let team="ABCDE12345",future=Date().addingTimeInterval(3600)
        func profile(_ id:String,_ grants:[String:Any])->[String:Any]{var e=grants;e["com.apple.developer.team-identifier"]=team;e["com.apple.application-identifier"]=team+"."+id;return ["ExpirationDate":future,"TeamIdentifier":[team],"ApplicationIdentifierPrefix":[team],"Entitlements":e]}
        let host:[String:Any] = ["com.apple.developer.system-extension.install":true,"com.apple.developer.driverkit.userclient-access":[DriverInstallPolicy.driverID]]
        let driver:[String:Any] = ["com.apple.developer.driverkit":true,"com.apple.developer.driverkit.family.networking":true,"com.apple.developer.driverkit.transport.usb":[["idVendor":0x37ad,"idProduct":0x0104]]]
        check(DriverInstallPolicy.profileIssues(profile(DriverInstallPolicy.hostID,host),bundleID:DriverInstallPolicy.hostID,team:team).isEmpty,"host grant consistency")
        check(DriverInstallPolicy.profileIssues(profile(DriverInstallPolicy.driverID,driver),bundleID:DriverInstallPolicy.driverID,team:team).isEmpty,"driver grant consistency")
        check(!DriverInstallPolicy.profileIssues(profile("other",host),bundleID:DriverInstallPolicy.hostID,team:team).isEmpty,"wrong app rejected")
        check(!DriverInstallPolicy.profileIssues(profile(DriverInstallPolicy.hostID,host),bundleID:DriverInstallPolicy.hostID,team:"OTHER12345").isEmpty,"wrong team rejected")
        var expired=profile(DriverInstallPolicy.hostID,host);expired["ExpirationDate"]=Date.distantPast
        check(!DriverInstallPolicy.profileIssues(expired,bundleID:DriverInstallPolicy.hostID,team:team).isEmpty,"expired profile rejected")
        for key in driver.keys{var invalid=driver;invalid[key]=nil;check(!DriverInstallPolicy.profileIssues(profile(DriverInstallPolicy.driverID,invalid),bundleID:DriverInstallPolicy.driverID,team:team).isEmpty,"missing driver capability")}
        check(DriverInstallPolicy.signedEntitlementIssues(driver,driver:true).isEmpty,"exact USB signing permissions")
        var unsafe=driver;unsafe["com.apple.developer.driverkit.allow-any-userclient-access"]=true
        check(!DriverInstallPolicy.signedEntitlementIssues(unsafe,driver:true).isEmpty,"no allow-any client bypass")
        let actual=DriverInstallPolicy.inspect(app:URL(fileURLWithPath:"build/Archer Control.app"))
        check(!actual.ready,"current development build cannot activate")
        let fake=FakeActivator(),checker=InstallCheck(),model=DriverInstallationModel(app:URL(fileURLWithPath:"/Applications/Test.app"),activator:fake,inspect:{checker.inspect($0)})
        model.refresh();pump{!model.checking};check(fake.callbacks.isEmpty,"refresh never installs")
        checker.set(false);model.activate();pump{!model.checking};check(fake.callbacks.isEmpty && !model.busy,"fresh failed preflight never submits")
        checker.set(true);model.activate();model.activate();pump{!model.checking}
        check(fake.callbacks.count==1 && model.busy,"one explicit activation only")
        fake.callbacks[0](.approval);check(model.busy,"approval remains pending")
        model.activate();check(fake.callbacks.count==1,"no duplicate while awaiting approval")
        fake.callbacks[0](.reboot);check(!model.busy && model.status.contains("reiniciar"),"reboot does not report active")
        fake.callbacks[0](.completed);check(model.status.contains("reiniciar"),"duplicate terminal event ignored")
        model.activate();pump{!model.checking};check(fake.callbacks.count==2,"explicit later request accepted")
        fake.callbacks[0](.failed("stale"));check(model.busy,"old callback cannot complete a new request")
        fake.callbacks[1](.completed);check(!model.busy && model.status.contains("activación"),"current completion accepted")
        print("Driver installation: \(checks) checks; profile/signature policy, fresh preflight, explicit submission, approval/reboot and stale callback rejection; no real activation")
    }
}
