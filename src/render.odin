package astro

import vk "vendor:vulkan"

RENDER_CALLBACK_FUNC :: #type proc(engine: ^Engine, render_ctx: ^Render_Context)

Render_Stage :: enum {
    COMPUTE,
    // SHADOW_PASS,
    OPAQUE_GEOMETRY,
    // SKYBOX,
    TRANSPARENT_GEOMETRY,
    // EFFECTS,
    // POST_PROCESS,
}

Pass :: enum {
    PRE,
    POST,
}

Render_Handle :: struct {
    stage: Render_Stage,
    priority: i32,
    callback: RENDER_CALLBACK_FUNC,
}

Renderer :: struct {
    callbacks : [dynamic]Render_Handle,
    callbacks_sorted: bool,
    iterator_index: int,

    rendering:b32,
    stage:Render_Stage, 

    render_ctx: Render_Context,
}

Render_Context :: struct {
    cmd: vk.CommandBuffer, 
    

}
renderer_render :: proc(self:^Renderer, engine:^Engine) {
    self.rendering = true
    if !self.callbacks_sorted && len(self.callbacks) > 0 {
        renderer_sort_callbacks(self)
    }
    





    // COMPUTE
    self.stage = .COMPUTE 

    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.render_ctx)
    //Engine Pass
    renderer_render_compute(self, engine, &self.render_ctx)
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.render_ctx)

    // OPAQUE_GEOEMTRY
    self.stage = .OPAQUE_GEOMETRY 
    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.render_ctx)
    //Engine Pass
    renderer_render_opaque(self, engine, &self.render_ctx)
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.render_ctx)


    // TRANSPARENT_GEOMETRY 
    self.stage = .TRANSPARENT_GEOMETRY 
    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.render_ctx)
    //Engine Pass
    renderer_render_transparent(self, engine, &self.render_ctx)
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.render_ctx)



    // SHADOW_PASS,
    // SKYBOX,
    // EFFECTS,
    // POST_PROCESS,



}


@(private="file")
renderer_render_custom :: proc(pass: Pass, self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool) {

    for i in self.iterator_index..<len(self.callbacks) {
        callback:= self.callbacks[i]

        if callback.stage != self.stage {
            return true
        }
        switch(pass) {
        case .PRE:
            if callback.priority > 0 {
                callback.callback(engine, render_ctx)
                self.iterator_index += 1
            } else {
                return true
            }
        case .POST:
            if callback.priority < 0 {
                callback.callback(engine, render_ctx)
                self.iterator_index += 1
            } else {
                return true
            }
        }
    }
    return true
}




@(private="file")
renderer_render_compute :: proc(self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool){

    

    return true
}

@(private="file")
renderer_render_opaque :: proc(self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool){

    

    return true
}


@(private="file")
renderer_render_transparent:: proc(self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool){

    

    return true
}







renderer_register_callback :: proc(stage: Render_Stage, priority: i32, callback_function: RENDER_CALLBACK_FUNC, loc:= #caller_location) -> (ok: bool){
    renderer:= GLOBALS.renderer
    assert(!renderer.rendering, "Cannot Register rendering callbacks during the rendering loop.", loc) 
    assert(priority != 0, "Cannot Register rendering callbacks with a priority of 0. 0 is reserved for Astro Engine rendering calls.", loc) 
    append(&renderer.callbacks, Render_Handle{stage, priority, callback_function})
    renderer.callbacks_sorted = false
    return true
}

renderer_clear_callbacks :: proc() {
    renderer:= GLOBALS.renderer
    clear(&renderer.callbacks)
}

renderer_sort_callbacks :: proc(self:^Renderer){



    self.callbacks_sorted = true
}


