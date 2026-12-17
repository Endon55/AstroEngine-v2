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

    vk_swapchain: vk.SwapchainKHR,
    swapchain_format: vk.Format,
    swapchain_extent: vk.Extent2D,
    swapchain_images: []vk.Image,
    swapchain_image_views: []vk.ImageView,
    swapchain_image_semaphores: []vk.Semaphore,

    frames: [SWAPCHAIN_FRAMES_BUFFERED] Frame_Data,
    frame_number: int,
    graphics_queue: vk.Queue,
    graphics_queue_family: u32,

    vma_allocator: vma.Allocator,
    main_deletion_queue: Deletion_Queue,

    input: Input,
    memory_manager: Memory_Manager,
    shader_manager: Shader_Manager,
    game_manager: Game_Manager,

    draw_image: Allocated_Image,
    depth_image: Allocated_Image,
    draw_extent: vk.Extent2D,
    render_scale: f32,
    
    master_layout: vk.PipelineLayout,

    background_layout: Pipeline_Layout,
    background_effect: Compute_Effect,
    current_background_effect: Compute_Effect_Kind,
    global_descriptor_allocator: Descriptor_Allocator,
    draw_image_descriptors: vk.DescriptorSet,

    imm_fence: vk.Fence,
    imm_command_buffer: vk.CommandBuffer,
    imm_command_pool: vk.CommandPool,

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


//The modulous here isn't that expensive since FRAME_OVERLAP is a power of 2
engine_get_current_frame :: #force_inline proc(self: ^Engine) -> ^Frame_Data #no_bounds_check {
    return &self.frames[self.frame_number % SWAPCHAIN_FRAMES_BUFFERED]
}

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
    self.render_scale = 1.0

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

    renderer_init(&self.renderer)
    GLOBALS.renderer = &self.renderer

    log.debugf("Initializing Memory Manager")
    create_engine_samplers(&self.samplers)
    GLOBALS.samplers = &self.samplers
    memory_manager_init(&self.memory_manager, self) or_return
    self.vma_allocator = self.memory_manager.vma_allocator
    log.debugf("Initializing Swapchain")
    engine_init_swapchain(self) or_return
    log.debugf("Initializing Engine Commands")
    engine_init_commands(self) or_return
    log.debugf("Initializing Sync Structures")
    engine_init_sync_structures(self) or_return

    log.debugf("Initializing Shader Manager")
    shader_manager_init(&self.shader_manager) or_return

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


