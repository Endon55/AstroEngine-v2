package astro

import "core:log"
import la "core:math/linalg"
import "base:runtime"
import "core:mem"
import "core:fmt"

import "vendor:glfw"
import vk "vendor:vulkan"

import vma "libs:vma"
import im "libs:imgui"


TITLE :: "Astro Engine v2"
DEFAULT_WINDOW_EXTENT :: vk.Extent2D{1280, 678}
DEFAULT_BACKGROUND :: Compute_Effect_Kind(.Sky)
SWAPCHAIN_FRAMES_BUFFERED :: 2
GLOBALS : ^Engine_Globals

/*
    Engine remaps the coordinate space to something more understandable as a lay-person such as the dumbass coding this.
    forward(+) backward(-) exist on the y-axis,
    right(+) left(-) x-axis,
    up(+) down(-) on the z axis.
    If we're moving on a flat surface in 3d space then all that changes is the xy coordinates.
    The final view matrix contains the shift and should have negligible performance penalty.
*/


Engine::struct {
    allocator: runtime.Allocator,
    logger: runtime.Logger,
    auditor: Audit_Context,

    window: glfw.WindowHandle,
    window_extent: vk.Extent2D,
    is_initialized: bool,
    stop_rendering: bool,

    //device
    vk_instance: vk.Instance,
    vk_physical_device: vk.PhysicalDevice,
    vk_surface: vk.SurfaceKHR,
    vk_device: vk.Device,

    vk_context: Vulkan_Creation_Context,



    vma_allocator: vma.Allocator,
    main_deletion_queue: Deletion_Queue,

    input: Input,
    memory_manager: Memory_Manager,
    shader_manager: Shader_Manager,
    game_manager: Game_Manager,

    master_layout: vk.PipelineLayout,

    background_layout: Pipeline_Layout,
    background_effect: Compute_Effect,
    current_background_effect: Compute_Effect_Kind,
    global_descriptor_allocator: Descriptor_Allocator,
    draw_image_descriptors: vk.DescriptorSet,
    white_image: Allocated_Image,
    black_image: Allocated_Image,
    grey_image: Allocated_Image,
    error_checkerboard_image: Allocated_Image,
    default_sampler_linear: vk.Sampler,
    default_sampler_nearest: vk.Sampler,
    single_image_layout: Descriptor_Layout,
    samplers: Engine_Samplers,
    default_material_data: Material_Instance,
    metal_rough_material: Metallic_Roughness,
    scene_layout: Descriptor_Layout,

    main_draw_context: Draw_Context,
    name_for_node: map[string]u32,
    scene: Scene,

    renderer: Renderer
}

Engine_Globals :: struct {
    DEFAULT_ALLOCATOR : runtime.Allocator,
    ENGINE_ALLOCATOR : runtime.Allocator,
    vma_allocator: ^vma.Allocator,
    vk_proc_address:  rawptr,

    vk_physical_device: vk.PhysicalDevice,
    vk_surface: vk.SurfaceKHR,
    vk_device: vk.Device,
    vk_context: ^Vulkan_Creation_Context,
    vk_instance:      vk.Instance,

    imgui_context:    ^im.Context,
    imgui_alloc_func: im.MemAllocFunc,
    imgui_free_func:  im.MemFreeFunc,
    imgui_user_data:  rawptr,

    main_deletion_queue: ^Deletion_Queue,
    input: ^Input,
    memory_manager: ^Memory_Manager,
    shader_manager: ^Shader_Manager, 
    samplers: ^Engine_Samplers,

    window: glfw.WindowHandle,
    window_extent: ^vk.Extent2D,
    renderer: ^Renderer,
    scene: ^Scene,
    

    auditor: ^Audit_Context,

}

Frame_Data :: struct {
    command_pool: vk.CommandPool,
    main_command_buffer : vk.CommandBuffer,
    swapchain_semaphore: vk.Semaphore,
    render_fence: vk.Fence,
    deletion_queue: Deletion_Queue,
    frame_descriptors: Descriptor_Allocator,
}

GPU_Scene_Data :: struct {
    view: la.Matrix4x4f32,
    proj: la.Matrix4x4f32,
    viewproj: la.Matrix4x4f32,
    
    camera_position: la.Vector3f32,
}

Background_Push_Constants :: struct {
    horizontal_fov: f32,
    vertical_fov: f32,
    draw_extent_x: f32,
    draw_extent_y: f32,
    camera_pitch: f32,
}

Compute_Effect_Kind :: enum {
    Gradient,
    Sky,
}

Compute_Effect :: struct {
    name:     cstring,
    pipeline: Shader_Pipeline,
    data:     Background_Push_Constants,
}

@(private)
g_logger: log.Logger

engine_update_scene :: proc(self: ^Engine) {
    clear(&self.main_draw_context.opaque_surfaces)

    for &hierarchy, i in self.scene.hierarchy {
        if hierarchy.parent == -1 {
            scene_draw_node(&self.scene, i, &self.main_draw_context)
        }
    }
    aspect := f32(self.window_extent.width) / f32(self.window_extent.height)

    if self.scene.scene_gpu_data != nil {
        // log.infof("Updating Camera")
        camera_update_transform(&self.scene.camera)
        self.scene.scene_gpu_data.view = self.scene.camera.view
        self.scene.scene_gpu_data.proj = matrix4_perspective_reverse_z_f32(
            f32(self.scene.camera.v_fov),
            aspect,
            0.1,
            true,
        )
        self.scene.scene_gpu_data.viewproj = la.matrix_mul(self.scene.scene_gpu_data.proj, self.scene.scene_gpu_data.view)
        self.scene.scene_gpu_data.camera_position = self.scene.camera.position
    }
}

@(require_results)
engine_run :: proc(self: ^Engine) -> (ok: bool) {
    monitor_info := get_primary_monitor_info()
    t: Timer
    timer_init(&t, monitor_info.refresh_rate)

    log.info("Entering main loop...")
    for !glfw.WindowShouldClose(self.window) {
        glfw.PollEvents()
        input_update(&self.input)

        if self.stop_rendering {
            glfw.WaitEvents()
            timer_init(&t, monitor_info.refresh_rate)
            continue
        }

        timer_tick(&t) 
        shader_manager_update(&self.shader_manager, self)
        game_manager_update(&self.game_manager, self)

        audit("Game Update")
        game_manager_game_update(&self.game_manager, &self.scene, self, f32(t.delta_time))
        audit()

        audit("Scene Update")
        engine_update_scene(self)
        audit()

        audit("UI Update")
        ui_update(self)
        audit()


        
        memory_manager_advance_frame(&self.memory_manager)

        audit("Engine Draw") 
        renderer_render(&self.renderer, self) or_return
        // engine_draw(self) or_return
        audit()

        when ODIN_DEBUG {

            if timer_check_fps_updated(t) {
                window_update_title_with_fps(self.window, TITLE, timer_get_fps(t))
            }
        }
        audit("Temp Free")
        free_all(context.temp_allocator)
        audit()
    }

    log.info("Exiting...")
    return true
}

engine_start :: proc() ->(ok:bool) {

    assert(DATA_FRAMES_BUFFERED > SWAPCHAIN_FRAMES_BUFFERED, "SWAPCHAIN and DATA frame count are incompatible")

    GLOBALS = new(Engine_Globals)
    defer {
        free(GLOBALS)
        fmt.println("Globals Freed")
    }
    GLOBALS.DEFAULT_ALLOCATOR = context.allocator

    when ODIN_DEBUG {
        context.logger = log.create_console_logger(opt = {.Level, .Terminal_Color}, ident = "ENGINE")
        defer log.destroy_console_logger(context.logger)
        track: mem.Tracking_Allocator
        mem.tracking_allocator_init(&track, context.allocator)
        context.allocator = mem.tracking_allocator(&track)
        defer {
            if len(track.allocation_map) > 0 {
                log.errorf("=== %v allocations not freed ===", len(track.allocation_map))
                for _, entry in track.allocation_map {
                    log.debugf("%v bytes @ %v", entry.size, entry.location)
                }
            }
            if len(track.bad_free_array) > 0 {
                log.errorf("=== %v incorrect frees ===", len(track.bad_free_array))
                for entry in track.bad_free_array {
                    log.debugf("%p @ %v", entry.memory, entry.location)
                }
            }
            mem.tracking_allocator_destroy(&track)
        }
    }

    engine := new(Engine)
    engine.logger = context.logger
    engine.allocator = context.allocator
    GLOBALS.ENGINE_ALLOCATOR = context.allocator
    ensure(engine != nil, "Failed to allocate 'Engine' object")
    defer free(engine)

    engine_init(engine) or_return
    defer engine_cleanup(engine)

    engine_run(engine) or_return

    return true
}

@(require_results)
engine_init :: proc(self: ^Engine) -> (ok: bool) {

    ensure(self != nil, "Invalid 'Engine' object")
    g_logger = context.logger

    self.window_extent = DEFAULT_WINDOW_EXTENT

    self.window = create_window(
        TITLE,
        self.window_extent.width,
        self.window_extent.height,
    ) or_return
    defer if !ok {
        destroy_window(self.window)
    }


    glfw.SetWindowUserPointer(self.window, self)

    glfw.SetFramebufferSizeCallback(self.window, callback_framebuffer_size)
    glfw.SetWindowIconifyCallback(self.window, callback_window_minimize)


    GLOBALS.window_extent = &self.window_extent
    GLOBALS.window = self.window 

    audit_init(&self.auditor)
    GLOBALS.auditor = &self.auditor


    log.debugf("Initializing Vulkan")
    engine_init_vulkan(self) or_return
    GLOBALS.main_deletion_queue = &self.main_deletion_queue
    GLOBALS.vk_context = &self.vk_context
    GLOBALS.vk_device = self.vk_device
    GLOBALS.vk_instance = self.vk_instance
    GLOBALS.vk_surface = self.vk_surface
    GLOBALS.vk_physical_device = self.vk_physical_device
    GLOBALS.vk_proc_address = rawptr(vk.GetInstanceProcAddr)

      log.debugf("Initializing Memory Manager")
    create_engine_samplers(&self.samplers)
    GLOBALS.samplers = &self.samplers
    memory_manager_init(&self.memory_manager, self) or_return
    self.vma_allocator = self.memory_manager.vma_allocator
    GLOBALS.vma_allocator = &self.vma_allocator
    log.debugf("Initializing Shader Manager")
    shader_manager_init(&self.shader_manager) or_return

    renderer_init(&self.renderer, self) or_return
    GLOBALS.renderer = &self.renderer


    log.debugf("Initializing Game Manager")
    game_manager_init(&self.game_manager, self, "", context.allocator) or_return

    log.debugf("Initializing Descriptors")
    engine_init_descriptors(self) or_return
    log.debugf("Initializing Pipelines")
    engine_init_pipelines(self) or_return
    log.debugf("Initializing ImGui")
    engine_init_imgui(self) or_return


    im.GetAllocatorFunctions(&GLOBALS.imgui_alloc_func, &GLOBALS.imgui_free_func, &GLOBALS.imgui_user_data)
    GLOBALS.imgui_context   = im.GetCurrentContext()

    log.debugf("Initializing Input")
    input_init(&self.input, self.window)
    log.debugf("Initializing Scene")
    engine_init_default_data(self) or_return
    self.is_initialized = true


    GLOBALS.main_deletion_queue = &self.main_deletion_queue
    GLOBALS.input = &self.input
    GLOBALS.shader_manager = &self.shader_manager

    GLOBALS.scene = &self.scene

    log.debugf("Starting Game")
    shader_manager_start_hot_reload(&self.shader_manager) or_return

    return true
}


engine_init_vulkan :: proc(self: ^Engine) -> (ok: bool){

    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    
    features:= Vulkan_Feature_Requirements {
        device_features_descriptor_buffers = {
            sType = .PHYSICAL_DEVICE_DESCRIPTOR_BUFFER_FEATURES_EXT,
            descriptorBuffer = true,
            descriptorBufferPushDescriptors = true,
            
        },
        device_features = {
            fillModeNonSolid = true,
            shaderSampledImageArrayDynamicIndexing = true,
        },
        device_features_11 = {
            sType = .PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
            shaderDrawParameters = true,
        },
        device_features_12 = {
            sType = .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
            bufferDeviceAddress = true,
            descriptorIndexing = true,
            runtimeDescriptorArray = true,
            vulkanMemoryModelAvailabilityVisibilityChains = false,
            descriptorBindingPartiallyBound = true,
            shaderSampledImageArrayNonUniformIndexing = true,
            uniformBufferStandardLayout = true,
        },
        device_features_13 = {
            sType =.PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
            dynamicRendering = true,
            synchronization2 = true,
        },
        device_features_dynamic_state_3 = {
            sType = .PHYSICAL_DEVICE_EXTENDED_DYNAMIC_STATE_3_FEATURES_EXT,
            extendedDynamicState3PolygonMode = true,
        }
    }
    features.device_extensions = make([dynamic]cstring, context.allocator)
    append(&features.device_extensions,
        vk.KHR_SWAPCHAIN_EXTENSION_NAME,
        vk.KHR_PIPELINE_LIBRARY_EXTENSION_NAME,
        vk.EXT_GRAPHICS_PIPELINE_LIBRARY_EXTENSION_NAME,
        vk.EXT_DESCRIPTOR_BUFFER_EXTENSION_NAME,
        vk.EXT_EXTENDED_DYNAMIC_STATE_3_EXTENSION_NAME,
        vk.KHR_UNIFORM_BUFFER_STANDARD_LAYOUT_EXTENSION_NAME,
        )
    log.debugf("---Creating Instance")
    create_vk_instance(&self.vk_context, features, self) or_return
    self.vk_instance = self.vk_context.vk_instance
    check(glfw.CreateWindowSurface(self.vk_instance, self.window, self.vk_context.allocation_callbacks , &self.vk_surface),) or_return

    defer if !ok {
        vk.DestroySurfaceKHR(self.vk_instance, self.vk_surface, nil)
    }

    log.debugf("---Selecting Physical Device")
    select_vk_physical_device(&self.vk_context, self.vk_surface) or_return
    log.debugf("---Creating Logical Device")
    create_vk_logical_device(&self.vk_context) or_return

    self.vk_physical_device = self.vk_context.physical_device.vk_physical_device
    self.vk_device = self.vk_context.vk_device
    
    log.debugf("Setting up deletion queue and allocators")
    deletion_queue_init(&self.main_deletion_queue, self.vk_device)

    return true 
}


engine_init_background_pipelines :: proc(self: ^Engine) -> (ok: bool) {

    sky, has_sky := shader_manager_get_shader(&self.shader_manager, "engine/background.comp")
    if !has_sky {
        return false
    }
    renderer:= &self.renderer

    self.background_effect = Compute_Effect {
        name = "Sky",
        data = {},
    }
    builder: Compute_Pipeline_Builder
    compute_pipeline_builder_init(&builder, &self.memory_manager, self.vk_device)
    compute_pipeline_builder_set_shader(&builder, sky)
    alloc_info := memory_manager_register_texture(renderer.draw_image) or_return
    pipeline_builder_bind_image(&builder, alloc_info, "background")
    pipeline_builder_bind_push_constants(&builder, &self.background_effect.data, {.COMPUTE})
    self.background_effect.pipeline = compute_pipeline_builder_build(&builder, self) or_return

    return true
}

engine_build_pipelines :: proc(self: ^Engine) -> (ok: bool) {

    vertex, has_vertex := shader_manager_get_shader(&self.shader_manager, "engine/mesh.vert")
    fragment, has_fragment := shader_manager_get_shader(&self.shader_manager, "engine/mesh.frag")
    if !has_vertex || !has_fragment {
        return false
    }
    material_pipelines := material_shader_rebuild_pipelines(
        &self.metal_rough_material.shader,
        self,
        vertex.spirv_bytes,
        fragment.spirv_bytes,
    ) or_return
    defer if !ok {
        vk.DestroyPipeline(self.vk_device, material_pipelines.opaque.pipeline, nil)
        vk.DestroyPipeline(self.vk_device, material_pipelines.transparent.pipeline, nil)
    }

    check(vk.DeviceWaitIdle(self.vk_device)) or_return

    old_background := self.background_effect.pipeline
    old_opaque := self.metal_rough_material.shader.opaque_pipeline.pipeline
    old_transparent := self.metal_rough_material.shader.transparent_pipeline.pipeline

    self.metal_rough_material.shader.opaque_pipeline = material_pipelines.opaque
    self.metal_rough_material.shader.transparent_pipeline = material_pipelines.transparent

    return true
}


engine_init_pipelines :: proc(self: ^Engine) -> (ok: bool) { 

    log.debugf("---Background Pipelines")
    engine_init_background_pipelines(self) or_return
    log.debugf("---Metalic Pipelines")
    metallic_roughness_build_pipeline(&self.metal_rough_material, self) or_return


    return true
}

engine_init_descriptors:: proc(self: ^Engine) -> (ok:bool) {
    // Pools size themselves from the layouts they allocate, so there is no ratio table to maintain.
    descriptor_allocator_init(&self.global_descriptor_allocator, self.vk_device, 64)

    descriptor_layout_init(&self.scene_layout, self.vk_device, "Scene Data")
    descriptor_layout_add(&self.scene_layout, 0, .UNIFORM_BUFFER, {.VERTEX, .FRAGMENT})
    descriptor_layout_build(&self.scene_layout) or_return
    deletion_queue_push(&self.main_deletion_queue, self.scene_layout)

    descriptor_layout_init(&self.single_image_layout, self.vk_device, "Single Image")
    descriptor_layout_add(&self.single_image_layout, 0, .COMBINED_IMAGE_SAMPLER, {.FRAGMENT})
    descriptor_layout_build(&self.single_image_layout) or_return
    deletion_queue_push(&self.main_deletion_queue, self.single_image_layout)

    for &frame in self.renderer.frames {
        descriptor_allocator_init(&frame.frame_descriptors, self.vk_device, 1000, {&self.scene_layout})
    }

    return true
}


engine_cleanup :: proc(self: ^Engine) {
    if !self.is_initialized {
        return
    }
    ensure(vk.DeviceWaitIdle(self.vk_device) == .SUCCESS)
    metallic_roughness_clear_resources(self.metal_rough_material)

    shader_manager_deinit(&self.shader_manager)
    for &mesh in self.scene.meshes {
        destroy_buffer(mesh.mesh_buffers.index_buffer)
        destroy_buffer(mesh.mesh_buffers.vertex_buffer)
    }
    destroy_mesh_assets(&self.scene.meshes)
    scene_deinit(&self.scene)
    delete(self.main_draw_context.opaque_surfaces)
    delete(self.name_for_node)

    game_manager_deinit(&self.game_manager, self)
    for &frame in self.renderer.frames {
        descriptor_allocator_destroy(&frame.frame_descriptors)
        vk.DestroyCommandPool(self.vk_device, frame.command_pool, nil)

        vk.DestroyFence(self.vk_device, frame.render_fence, nil)
        vk.DestroySemaphore(self.vk_device, frame.swapchain_semaphore, nil)

        deletion_queue_destroy(&frame.deletion_queue)
    }
    memory_manager_deinit(&self.memory_manager) 
    deletion_queue_destroy(&self.main_deletion_queue)
    descriptor_allocator_destroy(&self.global_descriptor_allocator)
    destroy_swapchain(&self.renderer)

    vk.DestroySurfaceKHR(self.vk_instance, self.vk_surface, nil)
    destroy_device(&self.vk_context)

    destroy_physical_device(&self.vk_context.physical_device)
    destroy_instance(&self.vk_context)

    destroy_window(self.window)
    audit_free(&self.auditor)
}


