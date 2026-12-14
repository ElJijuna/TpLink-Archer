import Foundation

final class RecoveryWorkerDeadlines:BootDeadlineScheduler {
    private struct Item {let at:UInt64;let action:()->Void}
    private let lock=NSLock()
    private var time:UInt64=1,next=0,items:[Int:Item]=[:],history=[()->Void]()
    var expireOnScheduleNumber:Int?
    var advanceWithoutDeliveryOnScheduleNumber:Int?
    var now:UInt64{lock.lock();defer{lock.unlock()};return time}
    private final class Token:BootDeadlineToken {
        let cancelAction:()->Void;init(_ cancel:@escaping()->Void){cancelAction=cancel}
        func cancel(){cancelAction()}
    }
    func schedule(at:UInt64,_ action:@escaping()->Void)->BootDeadlineToken {
        lock.lock();let id=next;next+=1;history.append(action);items[id]=Item(at:at,action:action)
        let silent=advanceWithoutDeliveryOnScheduleNumber==id+1
        if expireOnScheduleNumber==id+1 || silent{time=at}
        let expired=at<=time && !silent;if expired{items[id]=nil};lock.unlock()
        if expired{action()}
        return Token{[weak self] in guard let self=self else{return};self.lock.lock();self.items[id]=nil;self.lock.unlock()}
    }
    func advance(to time:UInt64){
        lock.lock();precondition(time>=self.time);self.time=time
        let ready=items.values.filter{$0.at<=time}.map{$0.action};items=items.filter{$0.value.at>time};lock.unlock()
        for action in ready{action()}
    }
    func forceCancelledReservationCallback(){lock.lock();let action=history[1];lock.unlock();action()}
}
final class RecoveryWorkerResults {
    private let lock=NSLock()
    let ready=DispatchSemaphore(value:0)
    private var values=[Result<BootControlSuccess,Error>]()
    func add(_ value:Result<BootControlSuccess,Error>){lock.lock();values.append(value);lock.unlock();ready.signal()}
    var count:Int{lock.lock();defer{lock.unlock()};return values.count}
    func first()->Result<BootControlSuccess,Error>{lock.lock();defer{lock.unlock()};return values[0]}
}
final class RecoveryWorkerWeakOwners {
    weak var job:BootControlJob?
    weak var success:BootControlSuccess?
}
