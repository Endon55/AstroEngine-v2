package astro

import "core:log"
import "core:time"
import "core:strings"


Audit_Context :: struct {
    targets: map[string]Audit_Target,
    stack: [dynamic]string
}
Audit_Target :: struct {
    packets: [dynamic]Audit_Packet, 
    is_open: bool,
}
Audit_Packet :: struct {
    //timestamp
    start_time :time.Time,
    duration :time.Duration,
}

audit_init :: proc(self: ^Audit_Context) {
    self.targets = make(map[string]Audit_Target)
}

audit :: proc {
    audit_open,
    audit_close,
    audit_open_g,
    audit_close_g,
}

audit_open_g:: #force_inline proc(audit_target: string) -> (ok: bool){
    return audit_open(GLOBALS.auditor, audit_target)
}
audit_open:: proc(self:^ Audit_Context, audit_target: string) -> (ok: bool){

    target: ^Audit_Target = &self.targets[audit_target]
    if target == nil {
        self.targets[strings.clone(audit_target)] = {}
        target = &self.targets[audit_target]
    }
    if target.packets == nil {
            target.packets = make([dynamic]Audit_Packet)
    } 
    if target.is_open {
        log.errorf("Attempting to open a second auditing on %v. Try closing the last one first", audit_target)
        return false
    } 
    
    append(&self.stack, audit_target)
    append(&target.packets, Audit_Packet{
        start_time = time.now(),
    })
    return true
}

audit_close_g:: #force_inline proc() -> (ok: bool){
    return audit_close(GLOBALS.auditor)
}
audit_close :: proc(self:^Audit_Context) ->(ok:bool){
    end_time:= time.now()
    assert(len(self.stack) > 0, "Audit Stack is empty")
    audit_target: string = pop(&self.stack)
    
    target: ^Audit_Target = &self.targets[audit_target]
    packet: ^Audit_Packet = &target.packets[len(target.packets) - 1] 
    packet.duration = time.diff(packet.start_time, end_time)

    return true
}



audit_free :: proc(self: ^Audit_Context) {

    for key, &target in self.targets {
        delete(key)
        if target.packets != nil {
            delete(target.packets)
        }
    }
    delete(self.targets)
    delete(self.stack)
}
