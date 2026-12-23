package astro

import "core:debug/trace"
import "core:log"
import "base:runtime"
import "core:sys/posix"
import "core:os"
import "core:fmt"

print_stack_trace :: proc() {
    capture:= trace.capture(2)
    locations, err := trace.resolve(capture)
    if err != nil {
       log.errorf("Failed to read stack trace") 
        return
    }
    defer trace.locations_destroy(locations)
    trace.print(locations)
}

sysfault_setup :: proc() {
    sa:posix.sigaction_t
    sa.sa_sigaction = sysfault_callback
    sa.sa_flags = {.SIGINFO}
    posix.sigemptyset(&sa.sa_mask)
    posix.sigaction(.SIGABRT, &sa, nil)
    posix.sigaction(.SIGFPE, &sa, nil)
    posix.sigaction(.SIGINT, &sa, nil)
    posix.sigaction(.SIGSEGV, &sa, nil)
    posix.sigaction(.SIGTERM, &sa, nil)
}

sysfault_callback :: proc "c" (sig: posix.Signal, info: ^posix.siginfo_t, ucontext:rawptr) {
    context = runtime.default_context()
    
    msg:=fmt.aprintf("System Fault: %s", sig, newline=true)
    posix.write(2, raw_data(msg), len(msg))
    print_stack_trace() 
    os.exit(-1)
}
