package astro

import "core:math"
import la "core:math/linalg"

import vk "vendor:vulkan"
import im "libs:imgui"
import im_vk "libs:imgui/backends/vulkan"



RENDER_CALLBACK_FUNC :: #type proc(engine: ^Engine, render_ctx: ^Render_Context)

Render_Stage :: enum {
    COMPUTE,
    // SHADOW_PASS,
    SKYBOX,
    OPAQUE_GEOMETRY,
    TRANSPARENT_GEOMETRY,
    UI,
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

    ctx: Render_Context,
}

Render_Context :: struct {
    cmd: vk.CommandBuffer, 
    frame: ^Frame_Data,
    swapchain_view: vk.ImageView,
    

}
renderer_render :: proc(self:^Renderer, engine:^Engine) -> (ok:bool) {
    self.rendering = true
    if !self.callbacks_sorted && len(self.callbacks) > 0 {
        renderer_sort_callbacks(self)
    }
    self.ctx.frame = engine_get_current_frame(engine)
    frame:= self.ctx.frame

    //waits for the gpu to finish working
    check(vk.WaitForFences(engine.vk_device, 1, &frame.render_fence, true, 1e9)) or_return
    check(vk.ResetFences(engine.vk_device, 1, &frame.render_fence)) or_return

    deletion_queue_flush(&frame.deletion_queue)
    descriptor_allocator_clear(&frame.frame_descriptors)

    swapchain_image_index: u32 = ---
    result := vk.AcquireNextImageKHR(engine.vk_device, engine.vk_swapchain, 1e9, frame.swapchain_semaphore, 0, &swapchain_image_index,)

    if result != .ERROR_OUT_OF_DATE_KHR && result != .SUBOPTIMAL_KHR {
        check(result) or_return
    }
    self.ctx.swapchain_view = engine.swapchain_image_views[swapchain_image_index]

    cmd := frame.main_command_buffer
    self.ctx.cmd = cmd

    check(vk.ResetCommandBuffer(cmd, {})) or_return
    
    cmd_begin_info := command_buffer_begin_info({.ONE_TIME_SUBMIT})

    engine.draw_extent = {
        width = u32(f32(min(engine.swapchain_extent.width, engine.draw_image.image_extent.width)) * engine.render_scale),
        height = u32(f32(min(engine.swapchain_extent.height, engine.draw_image.image_extent.height)) * engine.render_scale),
    }

    check(vk.BeginCommandBuffer(cmd, &cmd_begin_info)) or_return
    /*
        This whole section can be difficult to understand but the basic 'gist is that our image buffers contain garbage from the prvious frames. So transitioning them is more like re-initializing them to the state we need. During the lifetime of the frame the GPU is doing crazy bullshit to optimize the hell out out of the data which by the next frame leaves the buffers in an undefined state.
    */
    
    transition_image(cmd, engine.draw_image.image, .UNDEFINED, .GENERAL)



    // COMPUTE
    self.stage = .COMPUTE 
    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    //Engine Pass
    renderer_render_compute(self, engine, &self.ctx)
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.ctx)


    // SKYBOX
    self.stage = .SKYBOX
    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    //Engine Pass
    renderer_render_skybox(self, engine, &self.ctx) or_return
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.ctx)

    transition_image(cmd, engine.draw_image.image, .GENERAL, .COLOR_ATTACHMENT_OPTIMAL)
    transition_image(cmd, engine.depth_image.image, .UNDEFINED, .DEPTH_ATTACHMENT_OPTIMAL)

    // OPAQUE_GEOEMTRY
    self.stage = .OPAQUE_GEOMETRY 
    //Custom Pre-Pass
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    //Engine Pass
    renderer_render_opaque(self, engine, &self.ctx)
    //Custom Post-Pass
    renderer_render_custom(.POST, self, engine, &self.ctx)


    // TRANSPARENT_GEOMETRY 
    self.stage = .TRANSPARENT_GEOMETRY 
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    renderer_render_transparent(self, engine, &self.ctx)
    renderer_render_custom(.POST, self, engine, &self.ctx)



    transition_image(cmd, engine.draw_image.image, .COLOR_ATTACHMENT_OPTIMAL, .TRANSFER_SRC_OPTIMAL)

    transition_image(cmd, engine.swapchain_images[swapchain_image_index], .UNDEFINED, .TRANSFER_DST_OPTIMAL)

    copy_image_to_image(cmd, engine.draw_image.image, engine.swapchain_images[swapchain_image_index], engine.draw_extent, engine.swapchain_extent)

    transition_image(cmd, engine.swapchain_images[swapchain_image_index], .TRANSFER_DST_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL,)



    // UI 
    self.stage = .UI
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    renderer_render_ui(self, engine, &self.ctx)
    renderer_render_custom(.POST, self, engine, &self.ctx)


    // engine_draw_imgui(engine, cmd, engine.swapchain_image_views[swapchain_image_index])

    transition_image(cmd, engine.swapchain_images[swapchain_image_index], .COLOR_ATTACHMENT_OPTIMAL, .PRESENT_SRC_KHR,)

    check(vk.EndCommandBuffer(cmd)) or_return

    ready_for_present_semaphore := engine.swapchain_image_semaphores[swapchain_image_index]

    cmd_info := command_buffer_submit_info(cmd)
    signal_info := semaphore_submit_info({.ALL_GRAPHICS}, ready_for_present_semaphore)
    wait_info := semaphore_submit_info({.COLOR_ATTACHMENT_OUTPUT_KHR}, frame.swapchain_semaphore)
    
    submit := submit_info(&cmd_info, &signal_info, &wait_info)

    check(vk.QueueSubmit2(engine.graphics_queue, 1, &submit, frame.render_fence)) or_return


    present_info := vk.PresentInfoKHR {
        sType = .PRESENT_INFO_KHR,
        pSwapchains = &engine.vk_swapchain,
        swapchainCount = 1,
        pWaitSemaphores = &ready_for_present_semaphore,
        waitSemaphoreCount = 1,
        pImageIndices = &swapchain_image_index,
    }
    result = vk.QueuePresentKHR(engine.graphics_queue, &present_info)
    if result == .ERROR_OUT_OF_DATE_KHR || result == .SUBOPTIMAL_KHR {
        engine_resize_swapchain(engine) or_return
    } else {
        check(result) or_return
    }
 
    engine.frame_number += 1




    // SHADOW_PASS,
    // SKYBOX,
    // EFFECTS,
    // POST_PROCESS,


    return true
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


@(require_results)
renderer_render_skybox :: proc(self: ^Renderer, engine:^Engine, ctx: ^Render_Context) -> (ok: bool) {
    effect := &engine.background_effect

    effect.data.horizontal_fov = la.to_radians(engine.scene.camera.h_fov)
    effect.data.vertical_fov = engine.scene.camera.v_fov
    effect.data.camera_pitch = engine.scene.camera.pitch
    effect.data.draw_extent_x = f32(engine.draw_extent.width)
    effect.data.draw_extent_y = f32(engine.draw_extent.height)

    shader_pipeline_bind(&effect.pipeline, ctx.cmd, engine)
    shader_pipeline_bind_push_constants(&effect.pipeline, ctx.cmd, engine, &effect.data, {.COMPUTE})
    vk.CmdDispatch(ctx.cmd, 
        u32(math.ceil_f32(f32(engine.draw_extent.width) / 16.0)), 
        u32(math.ceil_f32(f32(engine.draw_extent.height) / 16.0)),
        1,)

    return true
}



@(private="file")
renderer_render_opaque :: proc(self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool){

    

    return true
}


@(private="file")
renderer_render_transparent:: proc(self:^Renderer, engine:^Engine, ctx:^Render_Context) ->(ok:bool){

    frame := engine_get_current_frame(engine)

    // Game draw records barriers/compute, which are illegal inside dynamic rendering.
    game_manager_game_draw(&engine.game_manager, &engine.scene, engine, ctx.cmd)

    color_attachment := attachment_info(engine.draw_image.image_view, nil, .COLOR_ATTACHMENT_OPTIMAL)
    depth_attachment := depth_attachment_info(engine.depth_image.image_view, .DEPTH_ATTACHMENT_OPTIMAL)

    render_info := rendering_info(engine.draw_extent, &color_attachment, &depth_attachment)
    vk.CmdBeginRendering(ctx.cmd, &render_info)


    viewport := vk.Viewport {
        x = 0,
        y = 0,
        width = f32(engine.draw_extent.width),
        height = f32(engine.draw_extent.height),
        minDepth = 0.0,
        maxDepth = 1.0,
    }

    vk.CmdSetViewport(ctx.cmd, 0, 1, &viewport)

    scissor := vk.Rect2D {
        offset = {x = 0, y = 0},
        extent = {width = engine.draw_extent.width, height = engine.draw_extent.height},
    }
    vk.CmdSetScissor(ctx.cmd, 0, 1, & scissor)
    if engine.scene.wireframe_mode {
        vk.CmdSetPolygonModeEXT(ctx.cmd, .LINE)
    }
    else {
        vk.CmdSetPolygonModeEXT(ctx.cmd, .FILL)
    }
    game_manager_game_render(&engine.game_manager, &engine.scene, engine, ctx.cmd)


    vk.CmdEndRendering(ctx.cmd)

    return true
}

renderer_render_ui:: proc(self:^Renderer, engine: ^Engine, ctx:^Render_Context) -> (ok: bool,) {

    color_attachment := attachment_info(ctx.swapchain_view, nil, .COLOR_ATTACHMENT_OPTIMAL)
    render_info := rendering_info(engine.swapchain_extent, &color_attachment, nil)

    vk.CmdBeginRendering(ctx.cmd, &render_info)
    im_vk.RenderDrawData(im.GetDrawData(), ctx.cmd)

    vk.CmdEndRendering(ctx.cmd)

    return
}



renderer_init :: proc(self:^Renderer) {
    self.callbacks = make([dynamic]Render_Handle)
}

renderer_deinit :: proc(self:^Renderer) {
    delete(self.callbacks)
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


