package astro

import "base:runtime"
import "core:log"
import "core:os"

import vk "vendor:vulkan"


MAX_SHADER_STAGES :: #config(MAX_SHADER_STAGES, 8)

Pipeline_Instance_Type :: enum {
    STANDARD,
    CUSTOM,
}

Pipeline_Instance :: struct {
    id: u32, 
    type: Pipeline_Instance_Type, 
    
}



Pipeline_Builder :: struct {
        shader_stages:           [dynamic; MAX_SHADER_STAGES]vk.PipelineShaderStageCreateInfo,
    input_assembly:          vk.PipelineInputAssemblyStateCreateInfo,
    rasterizer:              vk.PipelineRasterizationStateCreateInfo,
    color_blend_attachment:  vk.PipelineColorBlendAttachmentState,
    multisampling:           vk.PipelineMultisampleStateCreateInfo,
    pipeline_layout:         vk.PipelineLayout,
    depth_stencil:           vk.PipelineDepthStencilStateCreateInfo,
    render_info:             vk.PipelineRenderingCreateInfo,
    color_attachment_format: vk.Format,
    tessellation_state:      vk.PipelineTessellationStateCreateInfo,
    base_pipeline:           vk.Pipeline,
    base_pipeline_index:     i32,
    flags:                   vk.PipelineCreateFlags,
    allocator:               runtime.Allocator,
}

pipeline_builder_clear :: proc(self: ^Pipeline_Builder) {
    assert(self != nil)

    self.input_assembly = {
        sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
    }

    self.rasterizer = {
        sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
    }

    self.multisampling = {
        sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
    }

    self.depth_stencil = {
        sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
    }

    self.tessellation_state = {
        sType = .PIPELINE_TESSELLATION_STATE_CREATE_INFO,
    }
    self.render_info = {
        sType = .PIPELINE_RENDERING_CREATE_INFO
    }

    clear(&self.shader_stages)
    self.pipeline_layout = {}
    self.base_pipeline = {}
    self.base_pipeline_index = -1
    self.flags = {}
}

pipeline_builder_create_default :: proc() -> (builder: Pipeline_Builder) {
    pipeline_builder_clear(&builder)
    return
}

@(require_results)
pipeline_builder_build :: proc(
    self: ^ Pipeline_Builder,
    device: vk.Device,
) -> (pipeline: vk.Pipeline, ok: bool,) {

    viewport_state := vk.PipelineViewportStateCreateInfo {
        sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
        viewportCount = 1,
        scissorCount = 1,
    }

    color_blending := vk.PipelineColorBlendStateCreateInfo {
        sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        logicOpEnable = false,
        logicOp = .COPY,
        attachmentCount = 1,
        pAttachments = &self.color_blend_attachment,
    }
    
    vertex_input_info := vk.PipelineVertexInputStateCreateInfo {
        sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
    }

    dynamic_states := [?]vk.DynamicState{.VIEWPORT, .SCISSOR}
    dynamic_info := vk.PipelineDynamicStateCreateInfo {
        sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        pDynamicStates = raw_data(dynamic_states[:]),
        dynamicStateCount = u32(len(dynamic_states)),
    }


    pipeline_info := vk.GraphicsPipelineCreateInfo {
        sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
        // Connect the renderInfo to the pNext extension mechanism
        pNext               = &self.render_info,
        flags               = self.flags,
        stageCount          = u32(len(self.shader_stages)),
        pStages             = raw_data(&self.shader_stages),
        pVertexInputState   = &vertex_input_info,
        pInputAssemblyState = &self.input_assembly,
        pTessellationState  = &self.tessellation_state,
        pViewportState      = &viewport_state,
        pRasterizationState = &self.rasterizer,
        pMultisampleState   = &self.multisampling,
        pDepthStencilState  = &self.depth_stencil,
        pColorBlendState    = &color_blending,
        pDynamicState       = &dynamic_info,
        layout              = self.pipeline_layout,
        basePipelineHandle  = self.base_pipeline,
        basePipelineIndex   = self.base_pipeline_index,
    }

    check(vk.CreateGraphicsPipelines(device, 0, 1, &pipeline_info, nil, &pipeline), "Failed to create pipeline") or_return

    return pipeline, true
}

pipeline_builder_add_shader :: proc(self: ^Pipeline_Builder, shader: vk.ShaderModule, stage: vk.ShaderStageFlags, entry_point: cstring = "main",) {

    create_info := pipeline_shader_stage_create_info(stage, shader, entry_point)
    append(&self.shader_stages, create_info)
}

pipeline_builder_set_shaders :: proc(self: ^Pipeline_Builder, vertex_shader, fragment_shader: vk.ShaderModule,) {
    pipeline_builder_add_shader(self, vertex_shader, {.VERTEX})
    pipeline_builder_add_shader(self, fragment_shader, {.FRAGMENT})
}

pipeline_builder_set_input_topology :: proc(self: ^Pipeline_Builder, topology: vk.PrimitiveTopology, primitive_restart_enable: bool = false,) {

    self.input_assembly.topology = topology
    self.input_assembly.primitiveRestartEnable = b32(primitive_restart_enable)

}

pipeline_builder_set_polygon_mode :: proc(self: ^Pipeline_Builder, polygon_mode: vk.PolygonMode, line_width: f32 = 1.0,) {
    self.rasterizer.polygonMode = polygon_mode
    self.rasterizer.lineWidth = line_width
}

pipeline_builder_set_cull_mode :: proc(self:^Pipeline_Builder, cull_mode: vk.CullModeFlags, front_face: vk.FrontFace,) {
    self.rasterizer.cullMode = cull_mode
    self.rasterizer.frontFace = front_face
}

pipeline_builder_set_multisampling :: proc(self: ^Pipeline_Builder, rasterization_samples: vk.SampleCountFlags, min_sample_shading: f32 = 1.0, sample_mask: ^vk.SampleMask = nil, alpha_to_coverage_enable: bool = false, alpha_to_one_enable: bool = false,) {
    self.multisampling.rasterizationSamples = rasterization_samples
    self.multisampling.sampleShadingEnable = min_sample_shading < 1.0
    self.multisampling.minSampleShading = min_sample_shading
    self.multisampling.pSampleMask = sample_mask
    self.multisampling.alphaToCoverageEnable = b32(alpha_to_coverage_enable)
    self.multisampling.alphaToOneEnable = b32(alpha_to_one_enable)
}

pipeline_builder_set_multisampling_none :: proc(self: ^Pipeline_Builder) {
    pipeline_builder_set_multisampling(self, {._1})
}

pipeline_builder_set_blend_state :: proc(
    self: ^Pipeline_Builder,
    blend_enable: bool,
    src_color_blend: vk.BlendFactor,
    dst_color_blend: vk.BlendFactor,
    color_blend_op: vk.BlendOp,
    src_alpha_blend: vk.BlendFactor,
    dst_alpha_blend: vk.BlendFactor,
    alpha_blend_op: vk.BlendOp,
    color_write_mask: vk.ColorComponentFlags,
) {
    self.color_blend_attachment = {
        blendEnable         = b32(blend_enable),
        srcColorBlendFactor = src_color_blend,
        dstColorBlendFactor = dst_color_blend,
        colorBlendOp        = color_blend_op,
        srcAlphaBlendFactor = src_alpha_blend,
        dstAlphaBlendFactor = dst_alpha_blend,
        alphaBlendOp        = alpha_blend_op,
        colorWriteMask      = color_write_mask,
    }
}

pipeline_builder_enable_blending_additive :: proc(self: ^Pipeline_Builder) {
    self.color_blend_attachment.colorWriteMask = {.R,.G,.B,.A}
    self.color_blend_attachment.blendEnable = true
    self.color_blend_attachment.srcColorBlendFactor = .SRC_ALPHA
    self.color_blend_attachment.dstColorBlendFactor = .ONE
    self.color_blend_attachment.colorBlendOp = .ADD
    self.color_blend_attachment.srcAlphaBlendFactor = .ONE
    self.color_blend_attachment.dstAlphaBlendFactor = .ZERO
    self.color_blend_attachment.alphaBlendOp = .ADD
}

pipeline_builder_enable_blending_alphablend :: proc(self: ^Pipeline_Builder) {
    self.color_blend_attachment.colorWriteMask = {.R,.G,.B,.A}
    self.color_blend_attachment.blendEnable = true
    self.color_blend_attachment.srcColorBlendFactor = .SRC_ALPHA
    self.color_blend_attachment.dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA
    self.color_blend_attachment.colorBlendOp = .ADD
    self.color_blend_attachment.srcAlphaBlendFactor = .ONE
    self.color_blend_attachment.dstAlphaBlendFactor = .ZERO
    self.color_blend_attachment.alphaBlendOp = .ADD
}

pipeline_builder_disable_blending :: proc(self: ^Pipeline_Builder) {
    self.color_blend_attachment.colorWriteMask = {.R, .G, .B, .A}
    self.color_blend_attachment.blendEnable = false
}

pipeline_builder_set_color_attachment_format :: proc(self: ^Pipeline_Builder, format: vk.Format,) {
    self.color_attachment_format = format
    self.render_info.colorAttachmentCount = 1
    self.render_info.pColorAttachmentFormats = &self.color_attachment_format
}

pipeline_builder_set_depth_attachment_format :: proc(self: ^Pipeline_Builder, format: vk.Format,) {
    self.render_info.depthAttachmentFormat = format
}

pipeline_builder_enable_depth_test :: proc(self:^Pipeline_Builder, depth_write_enable: bool, op: vk.CompareOp) {
    self.depth_stencil.depthTestEnable = true
    self.depth_stencil.depthWriteEnable = b32(depth_write_enable)
    self.depth_stencil.depthCompareOp = op
    self.depth_stencil.depthBoundsTestEnable = false
    self.depth_stencil.stencilTestEnable = false
    self.depth_stencil.front = {}
    self.depth_stencil.back = {}
    self.depth_stencil.minDepthBounds = 0.0
    self.depth_stencil.maxDepthBounds = 1.0
}

pipeline_builder_disable_depth_test :: proc(self: ^Pipeline_Builder) {
    self.depth_stencil.depthTestEnable = false
    self.depth_stencil.depthWriteEnable = false
    self.depth_stencil.depthCompareOp = .NEVER
    self.depth_stencil.depthBoundsTestEnable = false
    self.depth_stencil.stencilTestEnable = false
    self.depth_stencil.front = {}
    self.depth_stencil.back = {}
    self.depth_stencil.minDepthBounds = 0.0
    self.depth_stencil.maxDepthBounds = 1.0
}

load_shader_module :: proc(device: vk.Device, file_path: string,) -> (shader: vk.ShaderModule, ok: bool,)#optional_ok {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    code, code_err := os.read_entire_file(file_path, context.temp_allocator)
    if code_err != nil {
        log.errorf("Failed to laod shader file [%s]: %#v", file_path, code_err)
        return
    }
    return create_shader_module(device, code)
}

// Builds a compute pipeline after checking the shader's descriptor bindings against `layout`.
compute_pipeline_create :: proc(device: vk.Device, layout: ^Pipeline_Layout, spirv: []byte, shader_name: string) -> (pipeline: vk.Pipeline, ok: bool) {
    pipeline_layout_validate_shader(layout, spirv, shader_name) or_return

    shader := create_shader_module(device, spirv) or_return
    defer vk.DestroyShaderModule(device, shader, nil)

    pipeline_create_info := vk.ComputePipelineCreateInfo {
        sType = .COMPUTE_PIPELINE_CREATE_INFO,
        layout = layout.handle,
        stage = pipeline_shader_stage_create_info({.COMPUTE}, shader, "main"),
    }

    check(vk.CreateComputePipelines(device, 0, 1, &pipeline_create_info, nil, &pipeline), "Failed to create compute pipeline") or_return
    return pipeline, true
}

create_shader_pipeline_compute :: proc(self: ^Engine, shader_name:string, layout: ^Pipeline_Layout, register_for_cleanup := true, loc:= #caller_location) -> (pipeline: vk.Pipeline, ok: bool) #optional_ok {

    shader_asset, found := shader_manager_get_shader(&self.shader_manager, shader_name, loc)
    if !found {
        log.warnf("Compute shader couldn't be found: %v", shader_name)
        return pipeline, false
    }

    pipeline = compute_pipeline_create(self.vk_device, layout, shader_asset.spirv_bytes, shader_name) or_return

    if register_for_cleanup {
        deletion_queue_push(&self.main_deletion_queue, pipeline)
    }

    return pipeline, true
}

create_shader_module :: proc(device: vk.Device, code: []byte,) -> (shader: vk.ShaderModule, ok: bool) #optional_ok {
    create_info := vk.ShaderModuleCreateInfo {
        sType = .SHADER_MODULE_CREATE_INFO,
        codeSize = len(code),
        pCode = cast(^u32)raw_data(code),
    }

    check(vk.CreateShaderModule(device, &create_info, nil, &shader), "Failed to create Shader Module",) or_return

    return shader, true
}



