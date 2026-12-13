// Fixed-schema, pull-based security events. Never retain a request, peer
// address, raw field, URL, body or exception in the event queue.
return function(S) {
    local GLib=import("GLib")
    S.Audit <- class {
        queue=null
        totals=null
        dropped=0
        capacity=0
        rate=0
        at=0
        credit=0
        clock=null
        constructor(limits,now=null) {
            queue=[]
            totals={}
            capacity=limits.eventQueue
            rate=limits.eventsPerSecond
            credit=rate*1000000
            clock=now==null?@() GLib.get_monotonic_time():now
            at=clock()
        }
        function record(protocol,status,id=null) {
            if (!(status in totals)) totals[status]<-0
            ++totals[status]
            local now=clock()
            if (now>at) {
                local elapsed=now-at
                credit=elapsed>=1000000?rate*1000000:credit+rate*elapsed
                if (credit>rate*1000000) credit=rate*1000000
                at=now
            }
            if (queue.len()>=capacity || credit<1000000) {++dropped;return}
            credit-=1000000
            queue.append(sqgi.json.stringify({protocol=protocol,status=status,
                requestId=id==null?GLib.uuid_string_random():id,timeUs=GLib.get_real_time()}))
        }
        function drain() {
            local batch=queue
            queue=[]
            return batch
        }
        function stats() {return {queued=queue.len(),dropped=dropped,byStatus=clone totals}}
    }
}
