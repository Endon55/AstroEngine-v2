package astro

import "core:log"

import vk "vendor:vulkan"

import im "libs:imgui"
import im_glfw "libs:imgui/backends/glfw"
import im_vk "libs:imgui/backends/vulkan"

ui_update :: proc(self: ^Engine) {
    // ImGUi new frame
    im_glfw.NewFrame()
    im_vk.NewFrame()
    im.NewFrame()

    game_manager_game_draw_ui(&self.game_manager, &self.scene, self)
    v := im.GetMainViewport()
    im.SetNextWindowPos({0, 0})
    im.SetNextWindowSize({250, v.WorkSize.y * .8})
    im.Begin("Hierarchy", nil, {.NoFocusOnAppearing, .NoCollapse, .NoResize})
    @(static) selected_node: i32 = -1
    // im.Text("Camera - %f, %f, %f", self.scene.camera.position.x, self.scene.camera.position.y, self.scene.camera.position.z)
    for &hierarchy, i in self.scene.hierarchy {
        if hierarchy.parent == -1 {
            ui_scene_tree(&self.scene, i, &selected_node)
        }
    }
    im.End()

    if im.Begin("Background", nil, {.AlwaysAutoResize}) {
        im.SliderFloat("Render scale", &self.renderer.render_scale, 0.3, 1.0)
    }
    im.End()


    //Compiler status 
    size: im.Vec2 = {
        v.WorkSize.x,
        v.WorkSize.y * .2
    }
    pos : im.Vec2 = {
        0,
        v.WorkSize.y - size.y,
        
    }
    im.SetNextWindowPos(pos)
    im.SetNextWindowSize(size)
    if im.Begin("Status", nil, {.NoFocusOnAppearing, .NoCollapse, .NoResize}) {
        ui_status_row("Game library", self.game_manager.library.build_status)
        ui_status_row("Shaders", self.shader_manager.build_status)
    }
    im.End()

    im.Render()
}

ui_scene_tree :: proc(scene: ^Scene, #any_int node: i32, selected_node: ^i32) -> i32 {
    name := scene_get_node_name(scene, node)
    label := len(name) == 0 ? "NO NODE" : name
    is_leaf := scene.hierarchy[node].first_child < 0
    flags: im.TreeNodeFlags = is_leaf ? {.Leaf, .Bullet} : {}

    if node == selected_node^ {
        flags += {.Selected}
    }

    // Make the node span the entire width
    flags += {.SpanFullWidth, .FramePadding}

    is_opened := im.TreeNodeExPtr(
        &scene.hierarchy[node], flags, "%s", cstring(raw_data(label)))

    // Check for clicks in the entire row area
    was_clicked := im.IsItemClicked()

    im.PushIDInt(node)
    {
        if was_clicked {
            log.debugf("Selected node: %d (%s)", node, label)
            selected_node^ = node
        }

        if is_opened {
            for ch := scene.hierarchy[node].first_child;
                ch != -1;
                ch = scene.hierarchy[ch].next_sibling {
                if sub_node := ui_scene_tree(scene, ch, selected_node); sub_node > -1 {
                    selected_node^ = sub_node
                }
            }
            im.TreePop()
        }
    }
    im.PopID()

    return selected_node^
}

ui_status_row :: proc(label: cstring, status: Build_Status) {
    size := im.GetFrameHeight()
    pos := im.GetCursorScreenPos()
    dl := im.GetWindowDrawList()
    center := im.Vec2{pos.x + size * 0.5, pos.y + size * 0.5}
    r := size * 0.3
    thickness := max(2, size * 0.1)

    switch status {
    case .Idle:
        im.DrawList_AddCircleFilled(dl, center, r * 0.4, im.ColorConvertFloat4ToU32({0.5, 0.5, 0.5, 1}))
    case .Compiling:
        t := f32(im.GetTime())
        start := t * 8
        im.DrawList_PathArcTo(dl, center, r, start, start + 4.5, 24)
        im.DrawList_PathStroke(dl, im.ColorConvertFloat4ToU32({1, 0.8, 0.2, 1}), thickness)
    case .Success:
        col := im.ColorConvertFloat4ToU32({0.2, 0.9, 0.3, 1})
        a := im.Vec2{center.x - r, center.y}
        b := im.Vec2{center.x - r * 0.3, center.y + r * 0.7}
        c := im.Vec2{center.x + r, center.y - r * 0.7}
        im.DrawList_AddLine(dl, a, b, col, thickness)
        im.DrawList_AddLine(dl, b, c, col, thickness)
    case .Failed:
        col := im.ColorConvertFloat4ToU32({0.95, 0.2, 0.2, 1})
        im.DrawList_AddLine(dl, {center.x - r, center.y - r}, {center.x + r, center.y + r}, col, thickness)
        im.DrawList_AddLine(dl, {center.x - r, center.y + r}, {center.x + r, center.y - r}, col, thickness)
    }

    im.Dummy({size, size})
    im.SameLine()
    im.Text("%s", label)
}

setup_imgui_style :: proc() {
    style := im.GetStyle()
    colors := &style.Colors

    // Base colors for a pleasant and modern dark theme with dark accents
    colors[im.Col.Text]                  = {0.92, 0.93, 0.94, 1.00}  // Light grey text for readability
    colors[im.Col.TextDisabled]          = {0.50, 0.52, 0.54, 1.00}  // Subtle grey for disabled text
    colors[im.Col.WindowBg]              = {0.14, 0.14, 0.16, 1.00}  // Dark background with a hint of blue
    colors[im.Col.ChildBg]               = {0.16, 0.16, 0.18, 1.00}  // Slightly lighter for child elements
    colors[im.Col.PopupBg]               = {0.18, 0.18, 0.20, 1.00}  // Popup background
    colors[im.Col.Border]                = {0.28, 0.29, 0.30, 0.60}  // Soft border color
    colors[im.Col.BorderShadow]          = {0.00, 0.00, 0.00, 0.00}  // No border shadow
    colors[im.Col.FrameBg]               = {0.20, 0.22, 0.24, 1.00}  // Frame background
    colors[im.Col.FrameBgHovered]        = {0.22, 0.24, 0.26, 1.00}  // Frame hover effect
    colors[im.Col.FrameBgActive]         = {0.24, 0.26, 0.28, 1.00}  // Active frame background
    colors[im.Col.TitleBg]               = {0.14, 0.14, 0.16, 1.00}  // Title background
    colors[im.Col.TitleBgActive]         = {0.16, 0.16, 0.18, 1.00}  // Active title background
    colors[im.Col.TitleBgCollapsed]      = {0.14, 0.14, 0.16, 1.00}  // Collapsed title background
    colors[im.Col.MenuBarBg]             = {0.20, 0.20, 0.22, 1.00}  // Menu bar background
    colors[im.Col.ScrollbarBg]           = {0.16, 0.16, 0.18, 1.00}  // Scrollbar background
    colors[im.Col.ScrollbarGrab]         = {0.24, 0.26, 0.28, 1.00}  // Dark accent for scrollbar grab
    colors[im.Col.ScrollbarGrabHovered]  = {0.28, 0.30, 0.32, 1.00}  // Scrollbar grab hover
    colors[im.Col.ScrollbarGrabActive]   = {0.32, 0.34, 0.36, 1.00}  // Scrollbar grab active
    colors[im.Col.CheckMark]             = {0.46, 0.56, 0.66, 1.00}  // Dark blue checkmark
    colors[im.Col.SliderGrab]            = {0.36, 0.46, 0.56, 1.00}  // Dark blue slider grab
    colors[im.Col.SliderGrabActive]      = {0.40, 0.50, 0.60, 1.00}  // Active slider grab
    colors[im.Col.Button]                = {0.24, 0.34, 0.44, 1.00}  // Dark blue button
    colors[im.Col.ButtonHovered]         = {0.28, 0.38, 0.48, 1.00}  // Button hover effect
    colors[im.Col.ButtonActive]          = {0.32, 0.42, 0.52, 1.00}  // Active button
    colors[im.Col.Header]                = {0.24, 0.34, 0.44, 1.00}  // Header color similar to button
    colors[im.Col.HeaderHovered]         = {0.28, 0.38, 0.48, 1.00}  // Header hover effect
    colors[im.Col.HeaderActive]          = {0.32, 0.42, 0.52, 1.00}  // Active header
    colors[im.Col.Separator]             = {0.28, 0.29, 0.30, 1.00}  // Separator color
    colors[im.Col.SeparatorHovered]      = {0.46, 0.56, 0.66, 1.00}  // Hover effect for separator
    colors[im.Col.SeparatorActive]       = {0.46, 0.56, 0.66, 1.00}  // Active separator
    colors[im.Col.ResizeGrip]            = {0.36, 0.46, 0.56, 1.00}  // Resize grip
    colors[im.Col.ResizeGripHovered]     = {0.40, 0.50, 0.60, 1.00}  // Hover effect for resize grip
    colors[im.Col.ResizeGripActive]      = {0.44, 0.54, 0.64, 1.00}  // Active resize grip
    colors[im.Col.Tab]                   = {0.20, 0.22, 0.24, 1.00}  // Inactive tab
    colors[im.Col.TabHovered]            = {0.28, 0.38, 0.48, 1.00}  // Hover effect for tab
    colors[im.Col.TabSelected]           = {0.24, 0.34, 0.44, 1.00}  // Active tab color (TabActive)
    colors[im.Col.TabDimmed]             = {0.20, 0.22, 0.24, 1.00}  // Unfocused tab (TabUnfocused)
    colors[im.Col.TabDimmedSelected]     = {0.24, 0.34, 0.44, 1.00}  // Active but unfocused tab (TabUnfocusedActive)
    colors[im.Col.DockingPreview]        = {0.24, 0.34, 0.44, 0.70}  // Docking preview
    colors[im.Col.DockingEmptyBg]        = {0.14, 0.14, 0.16, 1.00}  // Empty docking background
    colors[im.Col.PlotLines]             = {0.46, 0.56, 0.66, 1.00}  // Plot lines
    colors[im.Col.PlotLinesHovered]      = {0.46, 0.56, 0.66, 1.00}  // Hover effect for plot lines
    colors[im.Col.PlotHistogram]         = {0.36, 0.46, 0.56, 1.00}  // Histogram color
    colors[im.Col.PlotHistogramHovered]  = {0.40, 0.50, 0.60, 1.00}  // Hover effect for histogram
    colors[im.Col.TableHeaderBg]         = {0.20, 0.22, 0.24, 1.00}  // Table header background
    colors[im.Col.TableBorderStrong]     = {0.28, 0.29, 0.30, 1.00}  // Strong border for tables
    colors[im.Col.TableBorderLight]      = {0.24, 0.25, 0.26, 1.00}  // Light border for tables
    colors[im.Col.TableRowBg]            = {0.20, 0.22, 0.24, 1.00}  // Table row background
    colors[im.Col.TableRowBgAlt]         = {0.22, 0.24, 0.26, 1.00}  // Alternate row background
    colors[im.Col.TextSelectedBg]        = {0.24, 0.34, 0.44, 0.35}  // Selected text background
    colors[im.Col.DragDropTarget]        = {0.46, 0.56, 0.66, 0.90}  // Drag and drop target
    colors[im.Col.NavCursor]             = {0.46, 0.56, 0.66, 1.00}  // Navigation highlight (NavHighlight)
    colors[im.Col.NavWindowingHighlight] = {1.00, 1.00, 1.00, 0.70}  // Windowing highlight
    colors[im.Col.NavWindowingDimBg]     = {0.80, 0.80, 0.80, 0.20}  // Dim background for windowing
    colors[im.Col.ModalWindowDimBg]      = {0.80, 0.80, 0.80, 0.35}  // Dim background for modal windows

    // Style adjustments
    style.WindowRounding    = 8.0  // Softer rounded corners for windows
    style.FrameRounding     = 4.0  // Rounded corners for frames
    style.ScrollbarRounding = 6.0  // Rounded corners for scrollbars
    style.GrabRounding      = 4.0  // Rounded corners for grab elements
    style.ChildRounding     = 4.0  // Rounded corners for child windows

    style.WindowTitleAlign  = {0.50, 0.50}  // Centered window title
    style.WindowPadding     = {10.0, 10.0}  // Comfortable padding
    style.FramePadding      = {6.0, 4.0}    // Frame padding
    style.ItemSpacing       = {8.0, 8.0}    // Item spacing
    style.ItemInnerSpacing  = {8.0, 6.0}    // Inner item spacing
    style.IndentSpacing     = 22.0          // Indentation spacing

    style.ScrollbarSize     = 16.0  // Scrollbar size
    style.GrabMinSize       = 10.0  // Minimum grab size

    style.AntiAliasedLines  = true  // Enable anti-aliased lines
    style.AntiAliasedFill   = true  // Enable anti-aliased fill
}

engine_init_imgui :: proc(self: ^Engine) -> (ok: bool) {
    im.CHECKVERSION()
    renderer:= &self.renderer
   pool_sizes := []vk.DescriptorPoolSize {
        {.SAMPLER, 1000},
        {.COMBINED_IMAGE_SAMPLER, 1000},
        {.SAMPLED_IMAGE, 1000},
        {.STORAGE_IMAGE, 1000},
        {.UNIFORM_TEXEL_BUFFER, 1000},
        {.STORAGE_TEXEL_BUFFER, 1000},
        {.UNIFORM_BUFFER, 1000},
        {.STORAGE_BUFFER, 1000},
        {.UNIFORM_BUFFER_DYNAMIC, 1000},
        {.STORAGE_BUFFER_DYNAMIC, 1000},
        {.INPUT_ATTACHMENT, 1000},
    }
    pool_info := vk.DescriptorPoolCreateInfo {
        sType = .DESCRIPTOR_POOL_CREATE_INFO,
        flags = {.FREE_DESCRIPTOR_SET},
        maxSets = 1000,
        poolSizeCount = u32(len(pool_sizes)),
        pPoolSizes = raw_data(pool_sizes),
    }

    imgui_pool: vk.DescriptorPool
    check(vk.CreateDescriptorPool(self.vk_device, &pool_info, nil, &imgui_pool)) or_return

    im.CreateContext()
    defer if !ok {im.DestroyContext()}

    im_glfw.InitForVulkan(self.window, install_callbacks = true) or_return
    defer if !ok {im_glfw.Shutdown()}

    pipeline_info := im_vk.PipelineInfo {
        PipelineRenderingCreateInfo = {
            sType = .PIPELINE_RENDERING_CREATE_INFO,
            colorAttachmentCount = 1,
            pColorAttachmentFormats = &renderer.swapchain_format,
        },
        MSAASamples = {._1},
    }

    init_info := im_vk.InitInfo {
        ApiVersion = self.vk_context.api_version,
        Instance = self.vk_instance,
        PhysicalDevice = self.vk_physical_device,
        Device = self.vk_device,
        Queue = self.renderer.graphics_queue,
        DescriptorPool = imgui_pool,
        MinImageCount = 3,
        ImageCount = 3,
        UseDynamicRendering = true,
        PipelineInfoMain = pipeline_info,
    }

    im_vk.LoadFunctions(self.vk_context.api_version, proc "c" (function_name: cstring, user_data: rawptr) -> vk.ProcVoidFunction {
        engine := cast(^Engine)user_data
        return vk.GetInstanceProcAddr(engine.vk_instance, function_name)
    }, self,) or_return

    im_vk.Init(&init_info) or_return
    defer if !ok {im_vk.Shutdown()}

    im_vk_shutdown :: proc() {
        im_vk.Shutdown()
   }

    im_glfw_shutdown :: proc() {
        im_glfw.Shutdown()
    }


    deletion_queue_push(&self.main_deletion_queue, imgui_pool)
    deletion_queue_push(&self.main_deletion_queue, im_vk_shutdown)
    deletion_queue_push(&self.main_deletion_queue, im_glfw_shutdown)

    setup_imgui_style()

    return true
}



