import Foundation
import Security

struct DriverInstallReport {
    let issues:[String]
    var ready:Bool{issues.isEmpty}
}
enum DriverInstallPolicy {
    static let hostID="local.archer.control",driverID="local.archer.control.driver"
    static func applicationID(_ entitlements:[String:Any])->String? {
        entitlements["com.apple.application-identifier"] as? String
    }
    static func profileIssues(_ profile:[String:Any],bundleID:String,team:String,now:Date=Date())->[String] {
        var issues=[String]()
        guard let expiry=profile["ExpirationDate"] as? Date,expiry>now,
              let teams=profile["TeamIdentifier"] as? [String],teams.contains(team),
              let grants=profile["Entitlements"] as? [String:Any],grants["com.apple.developer.team-identifier"] as? String==team,let app=applicationID(grants),
              let prefixes=profile["ApplicationIdentifierPrefix"] as? [String],prefixes.contains(where:{app==$0+"."+bundleID}) else{return ["Perfil ausente, vencido o incompatible con el equipo y la app."]}
        if bundleID==driverID {
            if grants["com.apple.developer.driverkit"] as? Bool != true{issues.append("El perfil no concede DriverKit.")}
            if grants["com.apple.developer.driverkit.family.networking"] as? Bool != true{issues.append("El perfil no concede networking.")}
            let usb=grants["com.apple.developer.driverkit.transport.usb"] as? [[String:Any]] ?? []
            if !usb.contains(where:{($0["idVendor"] as? Int)==0x37ad && (($0["idProduct"] as? Int)==0x0104 || $0["idProduct"]==nil)}){issues.append("El perfil no concede acceso USB al Archer.")}
        }else {
            if grants["com.apple.developer.system-extension.install"] as? Bool != true{issues.append("El perfil no concede instalar extensiones.")}
            let access=grants["com.apple.developer.driverkit.userclient-access"]
            let clients=(access as? [String]) ?? (access as? String).map{[$0]} ?? []
            if !clients.contains(driverID) && !clients.contains("*"){issues.append("El perfil no concede comunicación con el controlador.")}
        }
        return issues
    }
    static func signedEntitlementIssues(_ e:[String:Any],driver:Bool)->[String] {
        if driver {
            let usb=e["com.apple.developer.driverkit.transport.usb"] as? [[String:Any]] ?? []
            return e["com.apple.developer.driverkit"] as? Bool == true && e["com.apple.developer.driverkit.family.networking"] as? Bool == true && usb.count==1 && (usb[0]["idVendor"] as? Int)==0x37ad && (usb[0]["idProduct"] as? Int)==0x0104 && e["com.apple.developer.driverkit.allow-any-userclient-access"]==nil ? []:["La extensión no tiene los permisos USB/networking esperados."]
        }
        let clients=e["com.apple.developer.driverkit.userclient-access"] as? [String] ?? []
        return e["com.apple.developer.system-extension.install"] as? Bool == true && clients==[driverID] ? []:["La app no tiene los permisos de instalación y comunicación esperados."]
    }
    private static func profile(_ url:URL)throws->[String:Any] {
        let size=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard size.isRegularFile==true,size.isSymbolicLink != true,let count=size.fileSize,count>0,count<=2_097_152 else{throw CocoaError(.fileReadCorruptFile)}
        let bytes=try Data(contentsOf:url);var decoder:CMSDecoder?
        guard CMSDecoderCreate(&decoder)==errSecSuccess,let decoder=decoder else{throw CocoaError(.fileReadCorruptFile)}
        let status=bytes.withUnsafeBytes{buffer -> OSStatus in
            guard let base=buffer.baseAddress,!buffer.isEmpty,buffer.count<=2_097_152 else{return errSecParam}
            return CMSDecoderUpdateMessage(decoder,base,buffer.count)
        }
        var content:CFData?
        guard status==errSecSuccess,CMSDecoderFinalizeMessage(decoder)==errSecSuccess,CMSDecoderCopyContent(decoder,&content)==errSecSuccess,let content=content,
              let dictionary=try PropertyListSerialization.propertyList(from:content as Data,format:nil) as? [String:Any] else{throw CocoaError(.fileReadCorruptFile)}
        // This is consistency screening. SystemExtensions validates the grant's
        // authenticity and system policy before it can activate the extension.
        return dictionary
    }
    private static func signature(_ url:URL)throws->(String,[String:Any]) {
        var code:SecStaticCode?,requirement:SecRequirement?,information:CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&code)==errSecSuccess,let code=code,
              SecRequirementCreateWithString("anchor apple generic" as CFString,[],&requirement)==errSecSuccess else{throw CocoaError(.fileReadCorruptFile)}
        let flags=SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckAllArchitectures|kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code,flags,requirement)==errSecSuccess,
              SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&information)==errSecSuccess,
              let info=information as? [String:Any],let team=info[kSecCodeInfoTeamIdentifier as String] as? String,!team.isEmpty,
              let e=info[kSecCodeInfoEntitlementsDict as String] as? [String:Any] else{throw CocoaError(.fileReadCorruptFile)}
        return (team,e)
    }
    static func inspect(app:URL,requireApplications:Bool=true)->DriverInstallReport {
        var issues=[String]()
        let canonical=app.resolvingSymlinksInPath().standardizedFileURL
        if canonical != app.standardizedFileURL{issues.append("La app debe ser un bundle directo, sin enlaces simbólicos.")}
        let applications=FileManager.default.urls(for:.applicationDirectory,in:.localDomainMask)+FileManager.default.urls(for:.applicationDirectory,in:.userDomainMask)
        if requireApplications && !applications.contains(where:{$0.standardizedFileURL==canonical.deletingLastPathComponent()}){issues.append("Mueve la app firmada a Aplicaciones antes de activar el controlador.")}
        let driver=canonical.appendingPathComponent("Contents/Library/SystemExtensions/ArcherUSB.dext")
        guard let host=Bundle(url:canonical),host.bundleIdentifier==hostID,
              let dext=Bundle(url:driver),dext.bundleIdentifier==driverID,
              dext.object(forInfoDictionaryKey:"CFBundlePackageType") as? String=="DEXT",
              let usage=dext.object(forInfoDictionaryKey:"OSBundleUsageDescription") as? String,!usage.isEmpty else{return DriverInstallReport(issues:issues+["Falta el paquete ArcherUSB firmado dentro de la app."])}
        do {
            let (team,hostEntitlements)=try signature(canonical),(driverTeam,driverEntitlements)=try signature(driver)
            if team != driverTeam{issues.append("App y controlador deben pertenecer al mismo equipo.")}
            issues += signedEntitlementIssues(hostEntitlements,driver:false)+signedEntitlementIssues(driverEntitlements,driver:true)
            for (url,id,e) in [(canonical,hostID,hostEntitlements),(driver,driverID,driverEntitlements)] {
                let p=try profile(url.appendingPathComponent("Contents/embedded.provisionprofile"))
                issues += profileIssues(p,bundleID:id,team:team)
                if applicationID(e) != applicationID(p["Entitlements"] as? [String:Any] ?? [:]){issues.append("La firma y el perfil no identifican la misma app.")}
            }
        }catch{issues.append("Faltan firmas Apple válidas o perfiles de aprovisionamiento legibles.")}
        return DriverInstallReport(issues:issues)
    }
}
