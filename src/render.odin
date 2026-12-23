package astro

import "core:log"

import vk "vendor:vulkan"
import "vendor:glfw"

import im "libs:imgui"
import im_vk "libs:imgui/backends/vulkan"



RENDER_CALLBACK_FUNC :: #type proc(engine: ^Engine, render_ctx: ^Render_Context)

Frame_Data :: struct {
    command_pool: vk.CommandPool,
    main_command_buffer : vk.CommandBuffer,
    swapchain_semaphore: vk.Semaphore,
    render_fence: vk.Fence,
    deletion_queue: Deletion_Queue,
}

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

    draw_image: Allocated_Image,
    depth_image: Allocated_Image,
    window: glfw.WindowHandle,

    vk_swapchain: vk.SwapchainKHR,
    swapchain_creation_ctx: Swapchain_Context,
    swapchain_format: vk.Format,
    swapchain_extent: vk.Extent2D,
    swapchain_images: []vk.Image,
    swapchain_image_views: []vk.ImageView,
    swapchain_image_semaphores: []vk.Semaphore,

    frame_number: int,
    frames: [SWAPCHAIN_FRAMES_BUFFERED] Frame_Data,
    draw_extent: vk.Extent2D,

    imm_fence: vk.Fence,
    imm_command_buffer: vk.CommandBuffer,
    imm_command_pool: vk.CommandPool,


    graphics_queue: vk.Queue,
    graphics_queue_family: u32,



    render_scale: f32,
    ctx: Render_Context,
}

Render_Context :: struct {
    cmd: vk.CommandBuffer, 
    frame: ^Frame_Data,
    arena_draw_frame: u32,
    swapchain_view: vk.ImageView,
    draw_image: ^Allocated_Image,
    depth_image: ^Allocated_Image,

}

Render_Info_PBR :: struct {
    model : Asset_Handle,
}
Render_Info_Custom :: struct {
     
}
Render_Info :: union {
    Render_Info_PBR,
    Render_Info_Custom,
}

renderer_render :: proc(self:^Renderer, engine:^Engine) -> (ok:bool) {
    self.rendering = true
    if !self.callbacks_sorted && len(self.callbacks) > 0 {
        renderer_sort_callbacks(self)
    }
    self.iterator_index = 0
    self.ctx.frame = get_current_frame(self)
    frame:= self.ctx.frame

    //waits for the gpu to finish working
    check(vk.WaitForFences(engine.vk_device, 1, &frame.render_fence, true, 1e9)) or_return
    check(vk.ResetFences(engine.vk_device, 1, &frame.render_fence)) or_return

    deletion_queue_flush(&frame.deletion_queue)

    swapchain_image_index: u32 = ---
    result := vk.AcquireNextImageKHR(engine.vk_device, self.vk_swapchain, 1e9, frame.swapchain_semaphore, 0, &swapchain_image_index,)

    if result != .ERROR_OUT_OF_DATE_KHR && result != .SUBOPTIMAL_KHR {
        check(result) or_return
    }
    self.ctx.swapchain_view = self.swapchain_image_views[swapchain_image_index]

    cmd := frame.main_command_buffer
    self.ctx.cmd = cmd
    self.ctx.arena_draw_frame = engine.memory_manager.draw_frame 

    check(vk.ResetCommandBuffer(cmd, {})) or_return
    
    cmd_begin_info := command_buffer_begin_info({.ONE_TIME_SUBMIT})

    self.draw_extent = {
        width = u32(f32(min(self.swapchain_extent.width, self.draw_image.image_extent.width)) * self.render_scale),
        height = u32(f32(min(self.swapchain_extent.height, self.draw_image.image_extent.height)) * self.render_scale),
    }

    check(vk.BeginCommandBuffer(cmd, &cmd_begin_info)) or_return


    /*
        This whole section can be difficult to understand but the basic 'gist is that our image buffers contain garbage from the prvious frames. So transitioning them is more like re-initializing them to the state we need. During the lifetime of the frame the GPU is doing crazy bullshit to optimize the hell out out of the data which by the next frame leaves the buffers in an undefined state.
    */
    
    transition_image(cmd, self.draw_image.image, .UNDEFINED, .GENERAL)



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

    transition_image(cmd, self.draw_image.image, .GENERAL, .COLOR_ATTACHMENT_OPTIMAL)
    transition_image(cmd, self.depth_image.image, .UNDEFINED, .DEPTH_ATTACHMENT_OPTIMAL)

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



    transition_image(cmd, self.draw_image.image, .COLOR_ATTACHMENT_OPTIMAL, .TRANSFER_SRC_OPTIMAL)

    transition_image(cmd, self.swapchain_images[swapchain_image_index], .UNDEFINED, .TRANSFER_DST_OPTIMAL)

    copy_image_to_image(cmd, self.draw_image.image, self.swapchain_images[swapchain_image_index], self.draw_extent, self.swapchain_extent)

    transition_image(cmd, self.swapchain_images[swapchain_image_index], .TRANSFER_DST_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL,)



    // UI 
    self.stage = .UI
    renderer_render_custom(.PRE, self, engine, &self.ctx)
    renderer_render_ui(self, engine, &self.ctx)
    renderer_render_custom(.POST, self, engine, &self.ctx)


    // engine_draw_imgui(engine, cmd, engine.swapchain_image_views[swapchain_image_index])

    transition_image(cmd, self.swapchain_images[swapchain_image_index], .COLOR_ATTACHMENT_OPTIMAL, .PRESENT_SRC_KHR,)

    check(vk.EndCommandBuffer(cmd)) or_return

    ready_for_present_semaphore := self.swapchain_image_semaphores[swapchain_image_index]

    cmd_info := command_buffer_submit_info(cmd)
    signal_info := semaphore_submit_info({.ALL_GRAPHICS}, ready_for_present_semaphore)
    wait_info := semaphore_submit_info({.COLOR_ATTACHMENT_OUTPUT_KHR}, frame.swapchain_semaphore)
    
    submit := submit_info(&cmd_info, &signal_info, &wait_info)

    check(vk.QueueSubmit2(self.graphics_queue, 1, &submit, frame.render_fence)) or_return


    present_info := vk.PresentInfoKHR {
        sType = .PRESENT_INFO_KHR,
        pSwapchains = &self.vk_swapchain,
        swapchainCount = 1,
        pWaitSemaphores = &ready_for_present_semaphore,
        waitSemaphoreCount = 1,
        pImageIndices = &swapchain_image_index,
    }
    result = vk.QueuePresentKHR(self.graphics_queue, &present_info)
    if result == .ERROR_OUT_OF_DATE_KHR || result == .SUBOPTIMAL_KHR {
        resize_swapchain(self) or_return
    } else {
        check(result) or_return
    }
 
    self.frame_number += 1




    // SHADOW_PASS,
    // SKYBOX,
    // EFFECTS,
    // POST_PROCESS,


    self.rendering = false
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
    //
    // effect.data.horizontal_fov = la.to_radians(engine.scene.camera.h_fov)
    // effect.data.vertical_fov = engine.scene.camera.v_fov
    // effect.data.camera_pitch = engine.scene.camera.pitch
    // effect.data.draw_extent_x = f32(self.draw_extent.width)
    // effect.data.draw_extent_y = f32(self.draw_extent.height)
    //
    // shader_pipeline_bind(&effect.pipeline, ctx.cmd, engine)
    // shader_pipeline_bind_push_constants(&effect.pipeline, ctx.cmd, engine, &effect.data, {.COMPUTE})
    // vk.CmdDispatch(ctx.cmd, 
    //     u32(math.ceil_f32(f32(self.draw_extent.width) / 16.0)), 
    //     u32(math.ceil_f32(f32(self.draw_extent.height) / 16.0)),
    //     1,)
    //
    return true
}

@(private="file")
renderer_render_opaque:: proc(self:^Renderer, engine:^Engine, ctx:^Render_Context) ->(ok:bool){

    frame := get_current_frame(self)
    scene := &engine.scene

    for &atype in scene.entity_types {

        // if atype.render_info == nil {
        // } 
        switch &info in atype.render_info {
        case nil:
            continue
        case Render_Info_PBR:
            pbr_bind(&info, ctx)
            
        case Render_Info_Custom:
            log.warnf("Sorry we don't support custom pipes yet :(((((((")
        }
        //make sure the asset mnger has loaded it, if not we'll try again next frame.
            //Bind the pipeline.
            //Run her through.

    }


    // Game draw records barriers/compute, which are illegal inside dynamic rendering.
    game_manager_game_draw(&engine.game_manager, &engine.scene, engine, ctx)
    color: vk.ClearValue = {
        color = {
            float32={0.0,0.0,0.0,0.0}
        }
    } 
    color_attachment := attachment_info(self.draw_image.image_view, nil, .COLOR_ATTACHMENT_OPTIMAL)
    depth_attachment := depth_attachment_info(self.depth_image.image_view, .DEPTH_ATTACHMENT_OPTIMAL)

    render_info := rendering_info(self.draw_extent, &color_attachment, &depth_attachment)
    vk.CmdBeginRendering(ctx.cmd, &render_info)


    viewport := vk.Viewport {
        x = 0,
        y = 0,
        width = f32(self.draw_extent.width),
        height = f32(self.draw_extent.height),
        minDepth = 0.0,
        maxDepth = 1.0,
    }

    vk.CmdSetViewport(ctx.cmd, 0, 1, &viewport)

    scissor := vk.Rect2D {
        offset = {x = 0, y = 0},
        extent = {width = self.draw_extent.width, height = self.draw_extent.height},
    }
    vk.CmdSetScissor(ctx.cmd, 0, 1, & scissor)
    if engine.scene.wireframe_mode {
        vk.CmdSetPolygonModeEXT(ctx.cmd, .LINE)
    }
    else {
        vk.CmdSetPolygonModeEXT(ctx.cmd, .FILL)
    }
    game_manager_game_render(&engine.game_manager, &engine.scene, engine, ctx)


    vk.CmdEndRendering(ctx.cmd)

    return true
}

@(private="file")
renderer_render_transparent :: proc(self:^Renderer, engine:^Engine, render_ctx:^Render_Context) ->(ok:bool){

    

    return true
}

renderer_render_ui:: proc(self:^Renderer, engine: ^Engine, ctx:^Render_Context) -> (ok: bool,) {

    color_attachment := attachment_info(ctx.swapchain_view, nil, .COLOR_ATTACHMENT_OPTIMAL)
    render_info := rendering_info(self.swapchain_extent, &color_attachment, nil)

    vk.CmdBeginRendering(ctx.cmd, &render_info)
    im_vk.RenderDrawData(im.GetDrawData(), ctx.cmd)

    vk.CmdEndRendering(ctx.cmd)

    return
}


//The modulous here isn't that expensive since FRAME_OVERLAP is a power of 2
@(private="file")
get_current_frame:: #force_inline proc(self: ^Renderer) -> ^Frame_Data #no_bounds_check {
    return &self.frames[self.frame_number % SWAPCHAIN_FRAMES_BUFFERED]
}



renderer_init :: proc(self:^Renderer, engine:^Engine) ->(ok:bool) {
    self.render_scale = 1.0
    self.callbacks = make([dynamic]Render_Handle)


    log.debugf("Initializing Swapchain")
    init_swapchain(self) or_return
    log.debugf("Initializing Engine Commands")
    init_command_pools(self) or_return
    log.debugf("Initializing Sync Structures")
    init_sync_structures(self) or_return

    self.ctx.draw_image = &self.draw_image
    self.ctx.depth_image = &self.draw_image

    return true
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

@(private="file")
create_swapchain :: proc(self: ^Renderer, extent: vk.Extent2D) -> (ok: bool) {

    ta := context.temp_allocator
    create_vk_swapchain(&GLOBALS.vk_context.swapchain_context, extent.width, extent.height)

    if self.vk_swapchain != {} {
        destroy_swapchain(self)
    }

    self.vk_swapchain = GLOBALS.vk_context.swapchain_context.vk_swapchain
    self.swapchain_extent = GLOBALS.vk_context.swapchain_context.vk_extent
    self.swapchain_format = GLOBALS.vk_context.swapchain_context.vk_surface_format.format
    swapchain_images, swapchain_images_err := swapchain_get_images(GLOBALS.vk_context.swapchain_context)

    if swapchain_images_err != false {
        log.errorf("Failed to build swapchain images: %#v", swapchain_images_err)
        return
    }

    swapchain_image_views, swapchain_image_views_err := swapchain_get_image_views(GLOBALS.vk_context.swapchain_context, swapchain_images)

    if swapchain_image_views_err != false {
        log.errorf("Failed to build swapchain image views: %#v", swapchain_image_views_err)
        return
    }
    self.swapchain_images = swapchain_images
    self.swapchain_image_views = swapchain_image_views
    
    graphics_queue, graphics_queue_err := device_get_universal_queue(GLOBALS.vk_context^)
    if graphics_queue_err != false {
        log.errorf("Failed to get graphics queue: %#v", graphics_queue_err)
    }

    graphics_queue_family, graphics_queue_family_err := device_get_universal_queue_index(GLOBALS.vk_context^)
    if graphics_queue_family_err != false {
        log.errorf("Failed to get graphics queue family: %#v", graphics_queue_family_err)
    }

    self.graphics_queue = graphics_queue
    self.graphics_queue_family = graphics_queue_family


    self.swapchain_image_semaphores = make([]vk.Semaphore, len(self.swapchain_images))
    defer if !ok {delete(self.swapchain_image_semaphores)}

    semaphore_create_info := semaphore_create_info()
    for &semaphore in self.swapchain_image_semaphores {
        check(vk.CreateSemaphore( GLOBALS.vk_device, &semaphore_create_info, nil, &semaphore)) or_return
    }

    return true
}

destroy_swapchain :: proc(self: ^Renderer) {
    vk_destroy_swapchain(GLOBALS.vk_device, self.vk_swapchain, GLOBALS.vk_context.allocation_callbacks)
    swapchain_destroy_image_views(GLOBALS.vk_context.swapchain_context, self.swapchain_image_views)

    for semaphore in self.swapchain_image_semaphores {
        vk.DestroySemaphore(GLOBALS.vk_device, semaphore, nil)
    }
    delete(self.swapchain_image_semaphores)
    delete(self.swapchain_image_views)
    delete(self.swapchain_images)
   
}
@(private="file")
init_swapchain :: proc(self: ^Renderer) -> (ok: bool){
    create_swapchain(self, GLOBALS.window_extent^) or_return

    monitor_width, monitor_height := get_monitor_resoution()

    draw_image_extent := vk.Extent3D {
        width = monitor_width,
        height = monitor_height,
        depth = 1,
    }

    //DRAW IMAGE
    self.draw_image.image_format = .R16G16B16A16_SFLOAT
    self.draw_image.image_extent = draw_image_extent
    self.draw_image.allocator = GLOBALS.vma_allocator^
    self.draw_image.device = GLOBALS.vk_device

    draw_image_usages := vk.ImageUsageFlags {
        .TRANSFER_SRC,
        .TRANSFER_DST,
        .STORAGE,
        .SAMPLED,
        .COLOR_ATTACHMENT,
    }

    self.draw_image = create_image_default(draw_image_extent, .R16G16B16A16_SFLOAT, draw_image_usages) or_return

    depth_image_usages := vk.ImageUsageFlags {
        .DEPTH_STENCIL_ATTACHMENT,
    }
    
    dimg_info := image_create_info(self.depth_image.image_format, depth_image_usages, draw_image_extent,)
    
    self.depth_image = create_image_default(draw_image_extent, .D32_SFLOAT, depth_image_usages) or_return

    return true
}
@(private="file")
resize_swapchain :: proc(self: ^Renderer) -> (ok: bool) {
    check(vk.DeviceWaitIdle(GLOBALS.vk_device)) or_return

    width, height := glfw.GetFramebufferSize(GLOBALS.window)
    GLOBALS.window_extent^ = {u32(width), u32(height)}
    // log.infof("Window Extent: %v", self.window_extent)
    // log.infof("Draw Extent: %v", self.draw_extent)
    create_swapchain(self, GLOBALS.window_extent^) or_return

    return true
}


@(private="file")
init_command_pools :: proc(self: ^Renderer) -> (ok: bool){


    command_pool_info := command_pool_create_info(self.graphics_queue_family, {.RESET_COMMAND_BUFFER},)

    for &frame in self.frames {
        
        deletion_queue_init(&frame.deletion_queue, GLOBALS.vk_device)
        
        check(vk.CreateCommandPool(GLOBALS.vk_device, &command_pool_info, nil, &frame.command_pool)) or_return

        cmd_alloc_info := command_buffer_allocate_info(frame.command_pool) 
        check(vk.AllocateCommandBuffers(GLOBALS.vk_device, &cmd_alloc_info, &frame.main_command_buffer)) or_return
    }

    check(vk.CreateCommandPool(GLOBALS.vk_device, &command_pool_info, nil, &self.imm_command_pool)) or_return

    cmd_alloc_info := command_buffer_allocate_info(self.imm_command_pool)
    check(vk.AllocateCommandBuffers(GLOBALS.vk_device, &cmd_alloc_info, &self.imm_command_buffer)) or_return
    deletion_queue_push(GLOBALS.main_deletion_queue, self.imm_command_pool)

    return true
}
@(private="file")
init_sync_structures :: proc(self: ^Renderer) -> (ok: bool){

    fence_create_info := fence_create_info({.SIGNALED})
    semaphore_create_info := semaphore_create_info()

    for &frame in self.frames {
        check(vk.CreateFence(GLOBALS.vk_device, &fence_create_info, nil, &frame.render_fence)) or_return

        check(vk.CreateSemaphore(GLOBALS.vk_device, &semaphore_create_info, nil, &frame.swapchain_semaphore)) or_return
    }

    check(vk.CreateFence(GLOBALS.vk_device, &fence_create_info, nil, &self.imm_fence)) or_return
    deletion_queue_push(GLOBALS.main_deletion_queue, self.imm_fence)

    return true
}


render_immediate_submit :: proc(self:^Engine, data: $T, 
    fn: proc(engine: ^Engine, cmd: vk.CommandBuffer, data: T),) -> (ok: bool,) {

    check(vk.ResetFences(self.vk_device, 1, &self.renderer.imm_fence)) or_return
    check(vk.ResetCommandBuffer(self.renderer.imm_command_buffer, {})) or_return

    cmd := self.renderer.imm_command_buffer

    cmd_begin_info := command_buffer_begin_info({.ONE_TIME_SUBMIT})

    check(vk.BeginCommandBuffer(cmd, &cmd_begin_info)) or_return

    fn(self, cmd, data)

    check(vk.EndCommandBuffer(cmd)) or_return

    cmd_info := command_buffer_submit_info(cmd)
    submit_info := submit_info(&cmd_info, nil, nil)

    check(vk.QueueSubmit2(self.renderer.graphics_queue, 1, &submit_info, self.renderer.imm_fence)) or_return
    check(vk.WaitForFences(self.vk_device, 1,  &self.renderer.imm_fence, true, 9999999999)) or_return

    return true
}



