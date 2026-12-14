import Foundation
// cancel must not invoke the action inline. An already queued action may still
// execute after cancellation, so consumers also guard their state atomically.
protocol BootDeadlineToken:AnyObject {func cancel()}
protocol BootDeadlineScheduler:AnyObject {
    var now:UInt64 {get}
    func schedule(at:UInt64,_ action:@escaping()->Void)->BootDeadlineToken
}
private final class SystemBootDeadlineToken:BootDeadlineToken {
    let item:DispatchWorkItem
    init(_ item:DispatchWorkItem){self.item=item}
    func cancel(){item.cancel()}
}
final class SystemBootDeadlines:BootDeadlineScheduler {
    static let shared=SystemBootDeadlines()
    var now:UInt64 {DispatchTime.now().uptimeNanoseconds}
    func schedule(at:UInt64,_ action:@escaping()->Void)->BootDeadlineToken {
        let item=DispatchWorkItem(block:action)
        DispatchQueue.global(qos:.userInitiated).asyncAfter(deadline:DispatchTime(uptimeNanoseconds:at),execute:item)
        return SystemBootDeadlineToken(item)
    }
}
