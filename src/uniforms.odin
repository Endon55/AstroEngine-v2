package astro

import "core:log"
import "core:reflect"
import "core:strings"
import vk "vendor:vulkan"
import "base:runtime"
import spirv "libs:spirv-reflect"
/*
    The basic gist of how descriptor sets and pipelines work is as follows.
    When you pass data to a shader it necessarily has a certain shape. A struct of 10 values,
    a single float, 1000 vertices. whatever. That shape is called a Layout. And a layout is given a number(think array index) which is called a Binding. 

    So if we had 10 pieces of data to Bind to a shader, each piece of data would be assigned a Binding(its index) and the layout of that individual piece of data.

    Sometimes those data pieces are images, and an image can be all sorts of sizes and formats, so instead when we create an image binding we're just binding a pointer to that image. So the shape of that data is the same as one pointer depending on 32/64 bit architecture.

    The bindings are already forming an array. We call that grouped array of bindings a Set. 
    A group of sets gets combined into a Pipeline Layout. This fully describes all the data that the pipeline needs.
    A Pipeline describles stages the shaders are going to go through. A compute shader has only one stage which simplifies the pipeline. But rendering pipelines have vertex, tessellation, geometry, and fragment shaders.

    IMPORTANT: Bindings are shared for each stage in the pipeline, and you must specify which stage pieces of data will be used for. So if we had set0,binding0 and stored a view matrix, 16 32bit floats or 64 bytes. We would have to specify that the Vertex shader wants that matrix. The fragment shader doesn't care at all about the view matrix but it does want some color data. It cannot try to bind that data to set0,binding0 because its already in use, if it does then it will recieve the view matrix but reinterprit those 64 bytes as some color data instead.
    So we should instead use set0,binding1 to store the color data.
*/

Shader_Resource :: union {
    Uniform_Binding,
    Texture_Binding,
    Buffer_Binding,
}

Shader_Pipeline :: struct {
    vk_device: vk.Device,
    pipeline_layout: Pipeline_Layout2,
    pipeline: vk.Pipeline,
    bind_point: vk.PipelineBindPoint,
    resources: [dynamic]Shader_Resource,
    binding_parameters: Binding_Parameters,
    set_arena_references: []Arena_Reference,
    push_constants: Push_Constants_Binding,
    //Ensures no double frees
    owns_layout: bool,
    owns_resources: bool,
}

Binding_Parameters :: struct {
    buffer_infos: []vk.DescriptorBufferBindingInfoEXT,
    set_buffer_indices: []u32,
    set_buffer_frame_offsets: []vk.DeviceSize,
}

Push_Constants_Binding :: struct {
    data_ptr: rawptr,
    type: typeid,
    offset: u32,
    stages: vk.ShaderStageFlags,
}

Binding :: struct {
    binding: u32,
    set: u32,
    type: vk.DescriptorType,
}
Uniform_Binding :: struct {
    using bind: Binding,
    mem_reference: Memory_Reference,
}
Texture_Binding :: struct {
    using bind:Binding,
    reference: Texture_Reference,
}

Buffer_Binding :: struct {
    using bind:Binding,
    reference: Allocated_Buffer
}

/*
    1. Bind Pipeline.
*/

shader_pipeline_bind :: proc(self: ^Shader_Pipeline, cmd: vk.CommandBuffer, engine:^Engine) {
    frame := engine.memory_manager.draw_frame 
    
    for i in 1..<len(self.pipeline_layout.set_layouts) {
        self.binding_parameters.set_buffer_frame_offsets[i] = self.set_arena_references[i].arena_offset + self.set_arena_references[i].descriptor_size * vk.DeviceSize(frame)
    }

    //1. Bind Pipeline
    vk.CmdBindPipeline(cmd, self.bind_point, self.pipeline) 
    //2. Bind All buffers used by this pipeline must always include the default descriptor buffer
    vk.CmdBindDescriptorBuffersEXT(cmd, u32(len(self.binding_parameters.buffer_infos)), raw_data(self.binding_parameters.buffer_infos))

    //3. Set for each set I need to specify where the descriptor lives (buffer index from Step 2, offset into that buffer)
    vk.CmdSetDescriptorBufferOffsetsEXT(cmd, self.bind_point, self.pipeline_layout.vk_layout, 0, self.pipeline_layout.sets, raw_data(self.binding_parameters.set_buffer_indices), raw_data(self.binding_parameters.set_buffer_frame_offsets))


    if self.push_constants.data_ptr != nil {
        
        vk.CmdPushConstants(cmd, self.pipeline_layout.vk_layout, self.push_constants.stages, self.push_constants.offset, size_of(self.push_constants.type), self.push_constants.data_ptr)
    }
}

shader_pipeline_bind_push_constants :: proc(self: ^Shader_Pipeline, cmd:vk.CommandBuffer, engine:^Engine, push_constants: ^$T, stage_flags: vk.ShaderStageFlags) {

    vk.CmdPushConstants(cmd, self.pipeline_layout.vk_layout, stage_flags, 0, size_of(T), push_constants)
}


shader_pipeline_destroy :: proc(self:^Shader_Pipeline,) {
    if self.owns_resources {
        delete(self.resources)

        delete(self.binding_parameters.set_buffer_indices)
        delete(self.binding_parameters.set_buffer_frame_offsets)
        delete(self.binding_parameters.buffer_infos)
        delete(self.set_arena_references)
    }

    if self.owns_layout {
        // Set 0 is the shared texture heap layout, which the memory manager owns.
        for &set_layout, i in self.pipeline_layout.set_layouts {
            if i == 0 {
                continue
            }
            delete(set_layout.binding_layouts)
            vk.DestroyDescriptorSetLayout(self.vk_device, set_layout.vk_layout, nil)
        }
        delete(self.pipeline_layout.set_layouts)
        vk.DestroyPipelineLayout(self.vk_device, self.pipeline_layout.vk_layout, nil)
    }

    vk.DestroyPipeline(self.vk_device, self.pipeline, nil)
    self^ = {}
}

Graphics_Pipeline_Options :: struct {
    
    shader_stages:           [dynamic; MAX_SHADER_STAGES]vk.PipelineShaderStageCreateInfo,
    input_assembly:          vk.PipelineInputAssemblyStateCreateInfo,
    rasterizer:              vk.PipelineRasterizationStateCreateInfo,
    color_blend_attachment:  vk.PipelineColorBlendAttachmentState,
    multisampling:           vk.PipelineMultisampleStateCreateInfo,
    depth_stencil:           vk.PipelineDepthStencilStateCreateInfo,
    render_info:             vk.PipelineRenderingCreateInfo,
    color_attachment_format: vk.Format,
    tessellation_state:      vk.PipelineTessellationStateCreateInfo,
    base_pipeline:           vk.Pipeline,
    base_pipeline_index:     i32,
    flags:                   vk.PipelineCreateFlags,
    allocator:               runtime.Allocator,

}

/*
    State shared by both builders. Resource binding (uniforms, images, buffers) lives here and works on either builder
    through subtype polymorphism, so the compute and graphics builders only add what is specific to them.
    Builders are not copyable once graphics state is set, since some of that state points back into the builder.
*/
Pipeline_Builder_Base :: struct {
    vk_device: vk.Device,
    reflect_layout: Reflected_Shaders,
    shader_pipeline: Shader_Pipeline,
    memory_manager: ^Memory_Manager,
    push_constants: Push_Constants_Binding,
    failed: bool,
}

Compute_Pipeline_Builder :: struct {
    using base: Pipeline_Builder_Base,
    shaders: Compute_Shaders,
    // Entry point names to build pipelines for. Empty means every entry point in the
    // shader module; build_all returns a map of entry point name -> pipeline.
    entry_points: []string,
}

Graphics_Pipeline_Builder :: struct {
    using base: Pipeline_Builder_Base,
    shaders: Render_Shaders,
    debug_enabled: b32,
    graphics: Graphics_Pipeline_Options,
}

@(private="file")
pipeline_builder_base_init :: proc(self: ^Pipeline_Builder_Base, memory_manager: ^Memory_Manager, device: vk.Device) {
    self.vk_device = device
    self.memory_manager = memory_manager
    self.shader_pipeline.resources = make([dynamic]Shader_Resource)
}

compute_pipeline_builder_init :: proc(self: ^Compute_Pipeline_Builder) -> (ok: bool) {
    pipeline_builder_base_init(self, GLOBALS.memory_manager, GLOBALS.vk_device)
    return true
}

compute_pipeline_builder_set_shader :: proc(self: ^Compute_Pipeline_Builder, compute: Shader, loc := #caller_location) {
    ok: bool
    self.shaders = {compute = compute}
    self.reflect_layout, ok = shaders_generate_raw_layout_compute(self.vk_device, self.shaders)
    if !ok {
        log.errorf("Could not generate the layout for the Compute Shader, %v", loc)
        self.failed = true
    }
}

// Restricts the build to specific entry points. Leave unset (or pass an empty slice) to
// build every entry point the shader module contains.
compute_pipeline_builder_set_entry_points :: proc(self: ^Compute_Pipeline_Builder, entry_points: []string) {
    self.entry_points = entry_points
}

graphics_pipeline_builder_init :: proc(self: ^Graphics_Pipeline_Builder) -> (ok: bool) {
    pipeline_builder_base_init(self, GLOBALS.memory_manager, GLOBALS.vk_device)

    self.graphics.input_assembly = {
        sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
    }
    self.graphics.rasterizer = {
        sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
    }
    self.graphics.multisampling = {
        sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
    }
    self.graphics.depth_stencil = {
        sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
    }
    self.graphics.tessellation_state = {
        sType = .PIPELINE_TESSELLATION_STATE_CREATE_INFO,
    }
    self.graphics.render_info = {
        sType = .PIPELINE_RENDERING_CREATE_INFO,
    }
    return true
}

graphics_pipeline_builder_set_shaders :: proc(self: ^Graphics_Pipeline_Builder, shaders: Render_Shaders, loc := #caller_location) {
    ok: bool
    self.shaders = shaders
    self.reflect_layout, ok = shaders_generate_raw_layout_render(self.vk_device, shaders)
    if !ok {
        log.errorf("Could not generate the layout for the Render Shaders, %v", loc)
        self.failed = true
    }
}

@(private = "file")
pipeline_builder_resolve_binding :: proc(
    self: ^Pipeline_Builder_Base,
    name: string,
    loc: runtime.Source_Code_Location,
) -> (
    set: u32,
    binding: u32,
    ok: bool,
) {
    if location, found := self.reflect_layout.binding_by_name[name]; found {
        return location.set, location.binding, true
    }
    log.errorf("Shader resource '%v' not found in reflected layout", name, location = loc)
    for available, _ in self.reflect_layout.binding_by_name {
        log.errorf("  available resource: %v", available)
    }
    self.failed = true
    return 0, 0, false
}

// ---------------------------------------------------------------------------
// Binding validation
// ---------------------------------------------------------------------------
// These checks compare the value the host is about to bind against the type
// SPIRV-Reflect extracted from the shader that will consume it. A mismatch here
// is almost always a CPU struct that drifted out of sync with a shader header,
// or an image whose view type doesn't match the shader declaration. Both used to
// manifest as an out-of-bounds descriptor access and a GPU hang, so report the
// exact offending value by name and refuse to build the pipeline.

@(private = "file")
pipeline_builder_type_name :: proc(T: typeid) -> string {
    ti := type_info_of(T)
    if ti != nil {
        if named, ok := ti.variant.(runtime.Type_Info_Named); ok {
            return named.name
        }
    }
    return "<unnamed>"
}

@(private = "file")
pipeline_builder_cstring :: proc(value: cstring) -> string {
    return value != nil ? string(value) : "<unnamed>"
}

@(private = "file")
pipeline_builder_shader_struct_name :: proc(reflection: Resource_Reflection) -> string {
    if reflection.type_description != nil {
        if name := pipeline_builder_cstring(reflection.type_description.type_name); name != "<unnamed>" {
            return name
        }
    }
    if reflection.block != nil && reflection.block.name != nil {
        return string(reflection.block.name)
    }
    return "<unnamed>"
}

@(private = "file")
pipeline_builder_is_buffer_descriptor :: proc(type: vk.DescriptorType) -> bool {
    #partial switch type {
    case .UNIFORM_BUFFER, .UNIFORM_BUFFER_DYNAMIC, .STORAGE_BUFFER, .STORAGE_BUFFER_DYNAMIC, .INLINE_UNIFORM_BLOCK:
        return true
    }
    return false
}

@(private = "file")
pipeline_builder_is_image_descriptor :: proc(type: vk.DescriptorType) -> bool {
    #partial switch type {
    case .SAMPLED_IMAGE, .STORAGE_IMAGE, .COMBINED_IMAGE_SAMPLER, .INPUT_ATTACHMENT:
        return true
    }
    return false
}

// Validates the CPU struct `T` against the block layout the shader declared for
// `name`. Checks field count, per-field offset and per-field size. Names are not
// required to match (shaders commonly use camelCase while host structs use
// snake_case), but offsets/sizes catch the dangerous drifts.
@(private = "file")
pipeline_builder_validate_uniform :: proc(
    self: ^Pipeline_Builder_Base,
    name: string,
    $T: typeid,
    loc: runtime.Source_Code_Location,
) {
    reflections, found := self.reflect_layout.binding_reflections[name]
    if !found do return

    cpu_name := pipeline_builder_type_name(T)
    cpu_fields := reflect.struct_fields_zipped(T)
    cpu_size := size_of(T)
    cpu_is_struct := reflect.underlying_type_kind(T) == .Struct

    for reflection in reflections {
        if !pipeline_builder_is_buffer_descriptor(reflection.descriptor_type) {
            log.errorf(
                "The struct passed for uniform '%v' is the problem: pipeline_builder_bind_uniform_ptr was called with CPU struct '%v', but shader '%v' (%v) declares set %v binding %v as %v, not a buffer.",
                name, cpu_name, reflection.shader_name, reflection.stage,
                reflection.set, reflection.binding, reflection.descriptor_type,
                location = loc,
            )
            self.failed = true
            continue
        }

        block := reflection.block
        if block == nil || block.member_count == 0 {
            // A buffer whose declaration has no named members (for example a
            // scalar or array block) can only be checked by size.
            if cpu_size < int(block != nil ? block.size : 0) {
                log.errorf(
                    "The struct passed for uniform '%v' is the problem: shader '%v' (%v) set %v binding %v needs %v byte(s), but CPU struct '%v' is only %v byte(s).",
                    name, reflection.shader_name, reflection.stage,
                    reflection.set, reflection.binding, block != nil ? block.size : 0,
                    cpu_name, cpu_size,
                    location = loc,
                )
                self.failed = true
            }
            continue
        }

        members := ([^]spirv.SpvReflectBlockVariable)(block.members)[:int(block.member_count)]
        shader_struct_name := pipeline_builder_shader_struct_name(reflection)

        if !cpu_is_struct {
            // A scalar/array uniform has no CPU fields to compare; the size check
            // at the bottom of the loop is the meaningful validation for it.
            used_size := u32(0)
            if len(members) > 0 {
                last := members[len(members) - 1]
                used_size = last.offset + last.size
            }
            if cpu_size < int(used_size) || cpu_size > int(block.padded_size) {
                log.errorf(
                    "The value passed for uniform '%v' is the problem: CPU type '%v' is %v byte(s), but shader struct '%v' needs %v byte(s) of members (padded block size %v).",
                    name, cpu_name, cpu_size, shader_struct_name, used_size, block.padded_size,
                    location = loc,
                )
                self.failed = true
            }
            continue
        }

        // A shader may legally prune unused trailing block members, so a CPU
        // struct with *more* fields is only a problem if it shifts something
        // (caught by the offset checks below) or grows past the declared block
        // (caught by the size check below). A shader with more fields than the
        // CPU struct is always a real mismatch though.
        if len(cpu_fields) < len(members) {
            log.errorf(
                "The struct passed for uniform '%v' is the problem: shader '%v' (%v) struct '%v' (set %v binding %v) has %v field(s), but CPU struct '%v' only has %v field(s).",
                name, reflection.shader_name, reflection.stage,
                shader_struct_name, reflection.set, reflection.binding,
                len(members), cpu_name, len(cpu_fields),
                location = loc,
            )
            self.failed = true
        }

        for i in 0..<min(len(cpu_fields), len(members)) {
            field := reflect.struct_field_at(T, i)
            member := members[i]
            field_size := reflect.size_of_typeid(field.type.id)
            member_name := pipeline_builder_cstring(member.name)

            if field.offset != uintptr(member.offset) {
                log.errorf(
                    "The struct passed for uniform '%v' is the problem: field %v '%v' is at CPU offset %v, but shader struct '%v' member '%v' is at offset %v.",
                    name, i, field.name, field.offset,
                    shader_struct_name, member_name, member.offset,
                    location = loc,
                )
                self.failed = true
            }
            if field_size != int(member.size) {
                log.errorf(
                    "The struct passed for uniform '%v' is the problem: field %v '%v' is %v byte(s) on the CPU, but shader struct '%v' member '%v' is %v byte(s).",
                    name, i, field.name, field_size,
                    shader_struct_name, member_name, member.size,
                    location = loc,
                )
                self.failed = true
            }
        }

        // `block.size` includes std140 tail padding, so the CPU struct is allowed
        // to be smaller than that. It must, however, cover every member the shader
        // declares and must not contain trailing fields the shader doesn't know.
        used_size := u32(0)
        if len(members) > 0 {
            last := members[len(members) - 1]
            used_size = last.offset + last.size
        }
        if cpu_size < int(used_size) || cpu_size > int(block.padded_size) {
            log.errorf(
                "The struct passed for uniform '%v' is the problem: CPU struct '%v' is %v byte(s), but shader struct '%v' needs %v byte(s) of members (padded block size %v).",
                name, cpu_name, cpu_size, shader_struct_name, used_size, block.padded_size,
                location = loc,
            )
            self.failed = true
        }
    }
}

@(private = "file")
pipeline_builder_shader_image_view_type :: proc(image: spirv.SpvReflectImageTraits) -> (view_type: vk.ImageViewType, ok: bool) {
    arrayed := image.arrayed != 0
    #partial switch image.dim {
    case ._1D:
        return arrayed ? .D1_ARRAY : .D1, true
    case ._2D:
        return arrayed ? .D2_ARRAY : .D2, true
    case ._3D:
        return .D3, !arrayed
    case .Cube:
        return arrayed ? .CUBE_ARRAY : .CUBE, true
    case:
        return .D2, false
    }
}

@(private = "file")
pipeline_builder_validate_image :: proc(
    self: ^Pipeline_Builder_Base,
    texture: Texture_Reference,
    name: string,
    loc: runtime.Source_Code_Location,
) {
    reflections, found := self.reflect_layout.binding_reflections[name]
    if !found do return

    image := texture.image

    for reflection in reflections {
        if !pipeline_builder_is_image_descriptor(reflection.descriptor_type) {
            log.errorf(
                "The image bound for shader resource '%v' is the problem: pipeline_builder_bind_image was called, but shader '%v' (%v) declares set %v binding %v as %v, not an image.",
                name, reflection.shader_name, reflection.stage,
                reflection.set, reflection.binding, reflection.descriptor_type,
                location = loc,
            )
            self.failed = true
            continue
        }
        if reflection.descriptor_type == .COMBINED_IMAGE_SAMPLER {
            log.errorf(
                "The image bound for shader resource '%v' is the problem: shader '%v' (%v) declares a combined image sampler, but pipeline_builder_bind_image only supplies an image view. Bind a sampler for this resource.",
                name, reflection.shader_name, reflection.stage,
                location = loc,
            )
            self.failed = true
            continue
        }

        // Check the view's dimensionality/array-ness, sample count, and (when
        // the shader actually declares one) the storage image format.
        expected_view, view_ok := pipeline_builder_shader_image_view_type(reflection.image)
        if view_ok && image.image_view_type != expected_view {
            log.errorf(
                "The image bound for shader resource '%v' is the problem: shader '%v' (%v) expects a %v view (dim %v, arrayed %v), but the supplied image is a %v view (%v, %vx%vx%v).",
                name, reflection.shader_name, reflection.stage,
                expected_view, reflection.image.dim, reflection.image.arrayed != 0,
                image.image_view_type, image.image_format,
                image.image_extent.width, image.image_extent.height, image.image_extent.depth,
                location = loc,
            )
            self.failed = true
        }

        shader_multisampled := reflection.image.ms != 0
        image_multisampled := image.image_sample_count != {._1}
        if shader_multisampled != image_multisampled {
            log.errorf(
                "The image bound for shader resource '%v' is the problem: shader '%v' (%v) expects a %v image, but the supplied image uses %v samples.",
                name, reflection.shader_name, reflection.stage,
                shader_multisampled ? "multisampled" : "single-sampled",
                image.image_sample_count,
                location = loc,
            )
            self.failed = true
        }

        // `image_format` is Unknown (0) for most sampled/storage declarations, so
        // only compare it when the shader explicitly requested a format.
        if reflection.image.image_format != .Unknown {
            expected_format := pipeline_builder_spv_image_format(reflection.image.image_format)
            if expected_format != .UNDEFINED && expected_format != image.image_format {
                log.errorf(
                    "The image bound for shader resource '%v' is the problem: shader '%v' (%v) declares image format %v, but the supplied image is %v.",
                    name, reflection.shader_name, reflection.stage,
                    expected_format, image.image_format,
                    location = loc,
                )
                self.failed = true
            }
        }
    }
}

// Maps the format qualifier SPIR-V uses for storage images to the matching
// Vulkan format. Only the formats this engine's shaders can request are needed.
@(private = "file")
pipeline_builder_spv_image_format :: proc(format: spirv.SpvImageFormat) -> vk.Format {
    #partial switch format {
    case .Rgba32f: return .R32G32B32A32_SFLOAT
    case .Rgba16f: return .R16G16B16A16_SFLOAT
    case .R32f:    return .R32_SFLOAT
    case .Rgba8:   return .R8G8B8A8_UNORM
    case .Rg32f:   return .R32G32_SFLOAT
    case .Rg16f:   return .R16G16_SFLOAT
    case .R16f:    return .R16_SFLOAT
    case .Rgba16:  return .R16G16B16A16_UNORM
    case .Rg16:    return .R16G16_UNORM
    case .Rg8:     return .R8G8_UNORM
    case .R16:     return .R16_UNORM
    case .R8:      return .R8_UNORM
    case .Rgba32i: return .R32G32B32A32_SINT
    case .Rgba16i: return .R16G16B16A16_SINT
    case .Rgba8i:  return .R8G8B8A8_SINT
    case .R32i:    return .R32_SINT
    case .Rg32i:   return .R32G32_SINT
    case .Rg16i:   return .R16G16_SINT
    case .Rg8i:    return .R8G8_SINT
    case .R16i:    return .R16_SINT
    case .R8i:     return .R8_SINT
    case .Rgba32ui: return .R32G32B32A32_UINT
    case .Rgba16ui: return .R16G16B16A16_UINT
    case .Rgba8ui:  return .R8G8B8A8_UINT
    case .R32ui:    return .R32_UINT
    case .Rg32ui:   return .R32G32_UINT
    case .Rg16ui:   return .R16G16_UINT
    case .Rg8ui:    return .R8G8_UINT
    case .R16ui:    return .R16_UINT
    case .R8ui:     return .R8_UINT
    case:           return .UNDEFINED
    }
}

pipeline_builder_bind_push_constants :: proc(self: ^Pipeline_Builder_Base, push_constants: ^$T, stage_flags: vk.ShaderStageFlags, offset: u32 = 0) {
    
    assert(push_constants != nil, "Invalid push constants pointer")
    self.push_constants = {
        data_ptr = rawptr(push_constants),
        type = T,
        offset = offset,
        stages = stage_flags,
    }
}


/*
    Uniforms are for relatively small amounts of data that you want to change regularly.
*/
pipeline_builder_bind_uniform_ptr :: proc(self: ^Pipeline_Builder_Base, data: ^^$T, name: string, loc := #caller_location) -> (mem_ref: Memory_Reference) {
    set, binding, found := pipeline_builder_resolve_binding(self, name, loc)
    if !found do return mem_ref

    pipeline_builder_validate_uniform(self, name, T, loc)

    uniform_binding: Uniform_Binding
    uniform_binding.set = set
    uniform_binding.binding = binding
    uniform_binding.mem_reference = memory_manager_bind_uniform(self.memory_manager, size_of(T))

    assert(uniform_binding.mem_reference.cpu_pointer != nil, "Got a bad pointer for the uniform")
    append(&self.shader_pipeline.resources, uniform_binding)

    data^ = cast(^T)uniform_binding.mem_reference.cpu_pointer
    return uniform_binding.mem_reference
}
pipeline_builder_bind_existing_uniform_ptr :: proc(self: ^Pipeline_Builder_Base, data: ^^$T, mem_reference: Memory_Reference, name: string, loc := #caller_location) {
    set, binding, found := pipeline_builder_resolve_binding(self, name, loc)
    if !found do return

    pipeline_builder_validate_uniform(self, name, T, loc)

    uniform_binding: Uniform_Binding
    uniform_binding.set = set
    uniform_binding.binding = binding
    uniform_binding.mem_reference = mem_reference

    assert(uniform_binding.mem_reference.cpu_pointer != nil, "Got a bad pointer for the uniform")
    append(&self.shader_pipeline.resources, uniform_binding)

    data^ = cast(^T)uniform_binding.mem_reference.cpu_pointer
}
/*
    Images are required to be it's own type of data.
*/
pipeline_builder_bind_image :: proc(self: ^Pipeline_Builder_Base, texture_reference: Texture_Reference, name: string, loc := #caller_location) {
    set, binding, found := pipeline_builder_resolve_binding(self, name, loc)
    if !found do return

    pipeline_builder_validate_image(self, texture_reference, name, loc)

    texture_binding: Texture_Binding

    texture_binding.reference = texture_reference 
    texture_binding.set = set
    texture_binding.binding = binding

    append(&self.shader_pipeline.resources, texture_binding)
}

pipeline_builder_bind_static_buffer :: proc(self: ^Pipeline_Builder_Base, buffer: Allocated_Buffer, name: string, loc := #caller_location) {
    set, binding, found := pipeline_builder_resolve_binding(self, name, loc)
    if !found do return

    append(&self.shader_pipeline.resources, Buffer_Binding{
        set = set,
        binding = binding,
        reference = buffer,
    })
}
/*
    Must be a pointer to an array or a struct that doesn't contain pointers. The data will be uploaded AS-IS.
    The buffer is owned by the engine's deletion queue, it lives until the owning module (game) is torn down.
 */
pipeline_builder_bind_new_static_buffer :: proc(self: ^Pipeline_Builder_Base, engine:^Engine, data:^$T, name: string, usage:vk.BufferUsageFlags = {.STORAGE_BUFFER}, loc:= #caller_location) -> (buffer: Allocated_Buffer){
    set, binding, found := pipeline_builder_resolve_binding(self, name, loc)
    if !found do return buffer

    log.debugf("Binding new Static Buffer")
    ok: bool 
    buffer, ok = upload_data(engine, data, usage)
    if !ok {
        self.failed = true
        log.errorf("Failed create new Static Buffer")
        return buffer
    } 
    deletion_queue_push(&engine.main_deletion_queue, buffer)
    append(&self.shader_pipeline.resources, Buffer_Binding{
        set = set,
        binding = binding,
        reference = buffer,
    })

    return buffer 

}

/*
    Shared build steps
*/

// Generates the vulkan pipeline layout (and the per-set descriptor layouts) from reflection into `pipeline`.
@(private="file")
pipeline_create_layout :: proc(self: ^Pipeline_Builder_Base, pipeline: ^Shader_Pipeline) -> (ok: bool) {
    pipeline.vk_device = self.vk_device
    pipeline.pipeline_layout = generate_vk_layout(self.vk_device, GLOBALS.memory_manager.universal_heap.set_layout^, &self.reflect_layout) or_return
    pipeline.owns_layout = true
    return true
}

// Reserves descriptor memory for every set of the pipeline (set 0 is the shared texture heap).
@(private="file")
pipeline_alloc_set_memory :: proc(pipeline: ^Shader_Pipeline,) {
    memory_manager:= GLOBALS.memory_manager
    sets := pipeline.pipeline_layout.sets
    pipeline.binding_parameters.set_buffer_indices = make([]u32, sets)
    pipeline.set_arena_references = make([]Arena_Reference, sets)
    pipeline.binding_parameters.set_buffer_frame_offsets = make([]vk.DeviceSize, sets)
    pipeline.binding_parameters.buffer_infos = make([]vk.DescriptorBufferBindingInfoEXT, 2)
    pipeline.binding_parameters.buffer_infos[0] = memory_manager.universal_heap.bind_info
    pipeline.binding_parameters.buffer_infos[1] = memory_manager.descriptor_arena.bind_info

    for i in 0..< sets {
        if i == 0 {
            pipeline.binding_parameters.set_buffer_indices[i] = 0
            pipeline.set_arena_references[0] = {}
            pipeline.binding_parameters.set_buffer_frame_offsets[i] = 0
        }
        else { 
            pipeline.binding_parameters.set_buffer_indices[i] = 1
            pipeline.set_arena_references[i] = memory_manager_register_descriptor(pipeline.pipeline_layout.set_layouts[i].total_set_size, memory_manager.frames_buffered) 
        }
    }
    pipeline.owns_resources = true
}

// Writes the descriptor of every resource into each frame's copy of its set.
@(private="file")
pipeline_write_resources :: proc(pipeline: ^Shader_Pipeline) -> (ok: bool) {
    memory_manager := GLOBALS.memory_manager
    sets := pipeline.pipeline_layout.sets
    base_ptr := memory_manager.descriptor_arena.buffer.cpu_write_ptr

    for resource in pipeline.resources {
        set, binding: u32
        get_info := vk.DescriptorGetInfoEXT{
            sType = .DESCRIPTOR_GET_INFO_EXT,
        }
        //Looping over each "frame" of the set buffer to fill with default data.
        for i in 0..< memory_manager.frames_buffered {
            ring_frame_offset: vk.DeviceSize = vk.DeviceSize(i) * memory_manager.uniform.frame_buffer_size
            data: rawptr
            switch res in resource{

            case Texture_Binding:
                set, binding = res.set, res.binding
                data = &vk.DescriptorImageInfo{
                    imageView = res.reference.image.image_view,
                }

            case Buffer_Binding:
                set, binding = res.set, res.binding
                data = &vk.DescriptorAddressInfoEXT {
                    sType = .DESCRIPTOR_ADDRESS_INFO_EXT,
                    address = res.reference.gpu_address,
                    range = res.reference.size,
                }

            case Uniform_Binding:
                set, binding = res.set, res.binding
                data = &vk.DescriptorAddressInfoEXT {
                    sType = .DESCRIPTOR_ADDRESS_INFO_EXT,
                    address = memory_manager.uniform.ring_buffer.gpu_address+ vk.DeviceAddress(ring_frame_offset + res.mem_reference.gpu_offset),
                    range = res.mem_reference.size,
                }
            }
            if set == 0 || set >= sets || int(binding) >= len(pipeline.pipeline_layout.set_layouts[set].binding_layouts) {
                log.errorf("Resource bound to set %v binding %v, which isn't a bindable slot in this pipeline (set 0 is the shared texture heap)", set, binding)
                return false
            }
            get_info.type = pipeline.pipeline_layout.set_layouts[set].binding_layouts[binding].type 
            switch get_info.type {
            case .COMBINED_IMAGE_SAMPLER:
                get_info.data.pCombinedImageSampler = cast(^vk.DescriptorImageInfo)data
                get_info.data.pCombinedImageSampler.imageLayout = .GENERAL
            case .SAMPLED_IMAGE:
                get_info.data.pSampledImage = cast(^vk.DescriptorImageInfo)data
                get_info.data.pCombinedImageSampler.imageLayout = .SHADER_READ_ONLY_OPTIMAL
            case .STORAGE_IMAGE: 
                get_info.data.pStorageImage = cast(^vk.DescriptorImageInfo)data
                get_info.data.pCombinedImageSampler.imageLayout = .GENERAL
            case .INPUT_ATTACHMENT:
                get_info.data.pInputAttachmentImage = cast(^vk.DescriptorImageInfo)data
                get_info.data.pCombinedImageSampler.imageLayout = .GENERAL

            case .UNIFORM_BUFFER, .UNIFORM_BUFFER_DYNAMIC, .INLINE_UNIFORM_BLOCK:
                get_info.data.pUniformBuffer = cast(^vk.DescriptorAddressInfoEXT)data
            case .STORAGE_BUFFER, .STORAGE_BUFFER_DYNAMIC:
                get_info.data.pStorageBuffer = cast(^vk.DescriptorAddressInfoEXT)data
            case .UNIFORM_TEXEL_BUFFER:
                get_info.data.pUniformTexelBuffer = cast(^vk.DescriptorAddressInfoEXT)data
            case .STORAGE_TEXEL_BUFFER:
                get_info.data.pStorageTexelBuffer = cast(^vk.DescriptorAddressInfoEXT)data
            case .SAMPLER, .ACCELERATION_STRUCTURE_NV, .ACCELERATION_STRUCTURE_KHR, .SAMPLE_WEIGHT_IMAGE_QCOM, .BLOCK_MATCH_IMAGE_QCOM, .TENSOR_ARM, .MUTABLE_EXT, .PARTITIONED_ACCELERATION_STRUCTURE_NV:
                log.errorf("I Don't support these descriptor types, they are an offront to God and I denounce them unequivically: %v", get_info.type)
                return false
            }
            offset := get_descriptor_offset(&pipeline.set_arena_references[set], i)
            dst := ptr_offset(base_ptr,
                offset + pipeline.pipeline_layout.set_layouts[set].binding_layouts[binding].offset)

            vk.GetDescriptorEXT(pipeline.vk_device, &get_info, int(get_descriptor_size(get_info.type)) , dst)
        }
    }
    return true
}

// Allocates descriptor memory, writes the bound resources, and hands the pipeline to the engine for cleanup.
@(private="file")
pipeline_finalize :: proc(self: ^Pipeline_Builder_Base, pipeline: ^Shader_Pipeline) -> (ok: bool) {
    pipeline_alloc_set_memory(pipeline)
    pipeline_write_resources(pipeline) or_return
    deletion_queue_push(GLOBALS.main_deletion_queue, pipeline^)
    return true
}

// Builds one compute pipeline per entry point. All of them share the union pipeline
// layout and the same descriptor set memory, so an entry point that doesn't use a
// binding simply ignores that descriptor. The returned map is keyed by entry point name.
//
// Leave `entry_points` empty to build every entry point in the shader module.
compute_pipeline_builder_build_all :: proc(self: ^Compute_Pipeline_Builder, engine: ^Engine) -> (pipelines: map[string]Shader_Pipeline, ok: bool) {
    defer delete_reflected_shaders(&self.reflect_layout)
    if self.failed {
        log.errorf("Compute Pipeline had an error before calling _build")
        delete(self.shader_pipeline.resources)
        return nil, false
    }

    shader := self.shaders.compute
    selected := self.entry_points
    if len(selected) == 0 {
        selected = shader.entry_points
    }
    if len(selected) == 0 {
        log.errorf("Compute shader '%v' has no entry points", shader.name)
        delete(self.shader_pipeline.resources)
        return nil, false
    }
    if len(self.entry_points) > 0 {
        for entry_point in self.entry_points {
            found := false
            for actual in shader.entry_points {
                if entry_point == actual {
                    found = true
                    break
                }
            }
            if !found {
                log.errorf("Compute shader '%v' has no entry point '%v'", shader.name, entry_point)
                delete(self.shader_pipeline.resources)
                return nil, false
            }
        }
    }

    owner := self.shader_pipeline
    self.shader_pipeline = {}
    owner.owns_resources = true
    defer if !ok {
        if pipelines != nil {
            for _, &pipeline in pipelines {
                vk.DestroyPipeline(self.vk_device, pipeline.pipeline, nil)
            }
            compute_pipelines_destroy(pipelines)
        }
        shader_pipeline_destroy(&owner)
    }

    pipeline_create_layout(self, &owner) or_return
    owner.bind_point = .COMPUTE
    pipeline_alloc_set_memory(&owner)
    pipeline_write_resources(&owner) or_return

    module := shader_get_module(&self.shaders.compute) or_return
    pipelines = make(map[string]Shader_Pipeline)
    for entry_point in selected {
        
        pipeline := owner
        // The group owner below frees the shared layout and descriptor memory.
        pipeline.owns_layout = false
        pipeline.owns_resources = false
        pipeline.push_constants = self.push_constants
        entry_point_c := strings.clone_to_cstring(entry_point, context.temp_allocator)
        pipeline_create_info := vk.ComputePipelineCreateInfo {
            sType = .COMPUTE_PIPELINE_CREATE_INFO,
            flags = {.DESCRIPTOR_BUFFER_EXT},
            layout = pipeline.pipeline_layout.vk_layout,
            stage = pipeline_shader_stage_create_info({.COMPUTE}, module, entry_point_c),
        }
        if !check(vk.CreateComputePipelines(self.vk_device, 0, 1, &pipeline_create_info, nil, &pipeline.pipeline), "Failed to create compute pipeline") {
            return nil, false
        }
        entry_point_key := strings.clone(entry_point)
        pipelines[entry_point_key] = pipeline
    }

    // The deletion queue is flushed in reverse order. Push the owner first so the
    // pipelines are destroyed before the shared layout they use.
    deletion_queue_push(&engine.main_deletion_queue, owner)
    for entry_point in selected {
        deletion_queue_push(&engine.main_deletion_queue, pipelines[entry_point])
    }
    return pipelines, true
}

// Frees the map and its entry point name keys. The pipelines themselves are owned by
// the engine's deletion queue, so this doesn't destroy them.
compute_pipelines_destroy :: proc(pipelines: map[string]Shader_Pipeline) {
    for entry_point, _ in pipelines {
        delete(entry_point)
    }
    delete(pipelines)
}

// Compatibility wrapper: builds every selected entry point and returns the first one.
// Use compute_pipeline_builder_build_all when you need the whole map.
compute_pipeline_builder_build :: proc(self: ^Compute_Pipeline_Builder, engine: ^Engine) -> (pipeline: Shader_Pipeline, ok: bool) {
    pipelines, built := compute_pipeline_builder_build_all(self, engine)
    if !built {
        return {}, false
    }
    defer compute_pipelines_destroy(pipelines)

    selected := self.entry_points
    if len(selected) == 0 {
        selected = self.shaders.compute.entry_points
    }
    if len(selected) == 0 {
        return {}, false
    }
    pipeline, ok = pipelines[selected[0]]
    return
}

graphics_pipeline_builder_build :: proc(self: ^Graphics_Pipeline_Builder) -> (pipeline: Shader_Pipeline, ok: bool) {
    
    defer delete_reflected_shaders(&self.reflect_layout)
    if self.failed {
        log.errorf("Graphics Pipeline had an error before calling _build")
        delete(self.shader_pipeline.resources)
        return pipeline, false
    }
    if self.shaders.geometry.name != "" && !GLOBALS.vk_context.physical_device.features.geometryShader {
        log.errorf("The selected Vulkan device does not support geometry shaders")
        delete(self.shader_pipeline.resources)
        return pipeline, false
    }
    if self.shaders.tessellation_control.name != "" {
        if !GLOBALS.vk_context.physical_device.features.tessellationShader {
            log.errorf("The selected Vulkan device does not support tessellation shaders")
            delete(self.shader_pipeline.resources)
            return pipeline, false
        }
        if self.graphics.input_assembly.topology != .PATCH_LIST || self.graphics.tessellation_state.patchControlPoints == 0 {
            log.errorf("Tessellation requires PATCH_LIST topology and a nonzero patch control point count")
            delete(self.shader_pipeline.resources)
            return pipeline, false
        }
    }
    pipeline = self.shader_pipeline
    defer if !ok {
        shader_pipeline_destroy(&pipeline)
    }

    pipeline_create_layout(self, &pipeline) or_return
    pipeline.bind_point = .GRAPHICS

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
        pAttachments = &self.graphics.color_blend_attachment,
    }

    vertex_input_info := vk.PipelineVertexInputStateCreateInfo {
        sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
    }

    dynamic_states := [?]vk.DynamicState{.VIEWPORT, .SCISSOR, .POLYGON_MODE_EXT}
    dynamic_info := vk.PipelineDynamicStateCreateInfo {
        sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        pDynamicStates = raw_data(dynamic_states[:]),
        dynamicStateCount = u32(len(dynamic_states)),
    }

    module_infos := make([dynamic]vk.PipelineShaderStageCreateInfo) 
    defer delete(module_infos)

    for stage in self.reflect_layout.stage_params {
        shader: ^Shader
        #partial switch stage.stage {
        case .VERTEX:
            shader = &self.shaders.vertex
        case .TESSELLATION_CONTROL:
            shader = &self.shaders.tessellation_control
        case .TESSELLATION_EVALUATION:
            shader = &self.shaders.tessellation_evaluation
        case .GEOMETRY:
            shader = &self.shaders.geometry
        case .FRAGMENT:
            shader = &self.shaders.fragment
        }
        if shader == nil {
            log.errorf("Unsupported graphics shader stage: %v", stage.stage)
            return pipeline, false
        }
        module, module_ok := shader_get_module(shader)
        if !module_ok {
            log.errorf("Failed to create shader module for %v", shader.name)
            return pipeline, false
        }
        // SPIRV-Reflect uses the first entry point for graphics stage interfaces.
        entry_point: cstring = "main"
        if len(shader.entry_points) > 0 {
            entry_point = strings.clone_to_cstring(shader.entry_points[0], context.temp_allocator)
        }
        append(&module_infos, pipeline_shader_stage_create_info({stage.stage}, module, entry_point))
    }
    flags := self.graphics.flags | {.DESCRIPTOR_BUFFER_EXT}
    pipeline_create_info := vk.GraphicsPipelineCreateInfo {
        sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
        // Connect the renderInfo to the pNext extension mechanism
        pNext               = &self.graphics.render_info,
        flags               = flags,
        stageCount          = u32(len(module_infos)),
        pStages             = raw_data(module_infos[:]),
        pVertexInputState   = &vertex_input_info,
        pInputAssemblyState = &self.graphics.input_assembly,
        pTessellationState  = &self.graphics.tessellation_state,
        pViewportState      = &viewport_state,
        pRasterizationState = &self.graphics.rasterizer,
        pMultisampleState   = &self.graphics.multisampling,
        pDepthStencilState  = &self.graphics.depth_stencil,
        pColorBlendState    = &color_blending,
        pDynamicState       = &dynamic_info,
        layout              = pipeline.pipeline_layout.vk_layout,
    }

    check(vk.CreateGraphicsPipelines(self.vk_device, 0, 1, &pipeline_create_info, nil, &pipeline.pipeline), "Failed to create graphics pipeline") or_return

    pipeline.push_constants = self.push_constants

    pipeline_finalize(self, &pipeline) or_return
    return pipeline, true
}

graphics_pipeline_builder_variant_enable_debug :: proc(self:^Graphics_Pipeline_Builder) {
    self.debug_enabled = true
}

// Graphics Options
graphics_pipeline_builder_set_input_topology :: proc(self: ^Graphics_Pipeline_Builder, topology: vk.PrimitiveTopology, primitive_restart_enable: bool = false,) {

    self.graphics.input_assembly.topology = topology
    self.graphics.input_assembly.primitiveRestartEnable = b32(primitive_restart_enable)

}

graphics_pipeline_builder_set_patch_control_points :: proc(self: ^Graphics_Pipeline_Builder, count: u32) {
    self.graphics.tessellation_state.patchControlPoints = count
}

graphics_pipeline_builder_set_polygon_mode :: proc(self: ^Graphics_Pipeline_Builder, polygon_mode: vk.PolygonMode, line_width: f32 = 1.0,) {
    self.graphics.rasterizer.polygonMode = polygon_mode
    self.graphics.rasterizer.lineWidth = line_width
}

graphics_pipeline_builder_set_cull_mode :: proc(self: ^Graphics_Pipeline_Builder, cull_mode: vk.CullModeFlags, front_face: vk.FrontFace,) {
    self.graphics.rasterizer.cullMode = cull_mode
    self.graphics.rasterizer.frontFace = front_face
}

graphics_pipeline_builder_set_multisampling :: proc(self: ^Graphics_Pipeline_Builder, rasterization_samples: vk.SampleCountFlags, min_sample_shading: f32 = 1.0, sample_mask: ^vk.SampleMask = nil, alpha_to_coverage_enable: bool = false, alpha_to_one_enable: bool = false,) {
    self.graphics.multisampling.rasterizationSamples = rasterization_samples
    self.graphics.multisampling.sampleShadingEnable = min_sample_shading < 1.0
    self.graphics.multisampling.minSampleShading = min_sample_shading
    self.graphics.multisampling.pSampleMask = sample_mask
    self.graphics.multisampling.alphaToCoverageEnable = b32(alpha_to_coverage_enable)
    self.graphics.multisampling.alphaToOneEnable = b32(alpha_to_one_enable)
}

graphics_pipeline_builder_set_multisampling_none :: proc(self: ^Graphics_Pipeline_Builder) {
    graphics_pipeline_builder_set_multisampling(self, {._1})
}

graphics_pipeline_builder_set_blend_state :: proc(
    self: ^Graphics_Pipeline_Builder,
    blend_enable: bool,
    src_color_blend: vk.BlendFactor,
    dst_color_blend: vk.BlendFactor,
    color_blend_op: vk.BlendOp,
    src_alpha_blend: vk.BlendFactor,
    dst_alpha_blend: vk.BlendFactor,
    alpha_blend_op: vk.BlendOp,
    color_write_mask: vk.ColorComponentFlags,
) {
    self.graphics.color_blend_attachment = {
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

graphics_pipeline_builder_enable_blending_additive :: proc(self: ^Graphics_Pipeline_Builder) {
    self.graphics.color_blend_attachment.blendEnable = true
    self.graphics.color_blend_attachment.colorWriteMask = {.R,.G,.B,.A}
    self.graphics.color_blend_attachment.srcColorBlendFactor = .SRC_ALPHA
    self.graphics.color_blend_attachment.dstColorBlendFactor = .ONE
    self.graphics.color_blend_attachment.colorBlendOp = .ADD
    self.graphics.color_blend_attachment.srcAlphaBlendFactor = .ONE
    self.graphics.color_blend_attachment.dstAlphaBlendFactor = .ZERO
    self.graphics.color_blend_attachment.alphaBlendOp = .ADD
}

graphics_pipeline_builder_enable_blending :: proc(self: ^ Graphics_Pipeline_Builder, srcColorBlendFactor, dstColorBlendFactor, srcAlphaBlendFactor, dstAlphaBlendFactor: vk.BlendFactor, colorBlendOp, alphaBlendOp : vk.BlendOp, colorWriteMask :vk.ColorComponentFlags = {.R, .G, .B, .A}) {
    self.graphics.color_blend_attachment.blendEnable = true
    self.graphics.color_blend_attachment.colorWriteMask = colorWriteMask
    self.graphics.color_blend_attachment.srcColorBlendFactor = srcColorBlendFactor
    self.graphics.color_blend_attachment.dstColorBlendFactor = dstColorBlendFactor
    self.graphics.color_blend_attachment.colorBlendOp = colorBlendOp
    self.graphics.color_blend_attachment.srcAlphaBlendFactor = srcAlphaBlendFactor
    self.graphics.color_blend_attachment.dstAlphaBlendFactor = dstAlphaBlendFactor
    self.graphics.color_blend_attachment.alphaBlendOp = alphaBlendOp
}


graphics_pipeline_builder_enable_blending_alphablend :: proc(self: ^Graphics_Pipeline_Builder) {
    self.graphics.color_blend_attachment.blendEnable = true
    self.graphics.color_blend_attachment.colorWriteMask = {.R,.G,.B,.A}
    self.graphics.color_blend_attachment.srcColorBlendFactor = .SRC_ALPHA
    self.graphics.color_blend_attachment.dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA
    self.graphics.color_blend_attachment.colorBlendOp = .ADD
    self.graphics.color_blend_attachment.srcAlphaBlendFactor = .ONE
    self.graphics.color_blend_attachment.dstAlphaBlendFactor = .ZERO
    self.graphics.color_blend_attachment.alphaBlendOp = .ADD
}

graphics_pipeline_builder_disable_blending :: proc(self: ^Graphics_Pipeline_Builder) {
    self.graphics.color_blend_attachment.colorWriteMask = {.R, .G, .B, .A}
    self.graphics.color_blend_attachment.blendEnable = false
}
graphics_pipeline_builder_set_attachment_formats_default :: proc(self: ^Graphics_Pipeline_Builder) {
    self.graphics.color_attachment_format = GLOBALS.renderer.draw_image.image_format 
    self.graphics.render_info.colorAttachmentCount = 1
    self.graphics.render_info.pColorAttachmentFormats = &self.graphics.color_attachment_format   
    self.graphics.render_info.depthAttachmentFormat = GLOBALS.renderer.depth_image.image_format 
}
graphics_pipeline_builder_set_attachment_format_color :: proc(self: ^Graphics_Pipeline_Builder, format: vk.Format,) {
    self.graphics.color_attachment_format = format
    self.graphics.render_info.colorAttachmentCount = 1
    self.graphics.render_info.pColorAttachmentFormats = &self.graphics.color_attachment_format
}

graphics_pipeline_builder_set_attachment_format_depth :: proc(self: ^Graphics_Pipeline_Builder, format: vk.Format,) {
    self.graphics.render_info.depthAttachmentFormat = format
}

graphics_pipeline_builder_enable_depth_test :: proc(self:^Graphics_Pipeline_Builder, depth_write_enable: bool, op: vk.CompareOp) {
    self.graphics.depth_stencil.depthTestEnable = true
    self.graphics.depth_stencil.depthWriteEnable = b32(depth_write_enable)
    self.graphics.depth_stencil.depthCompareOp = op
    self.graphics.depth_stencil.depthBoundsTestEnable = false
    self.graphics.depth_stencil.stencilTestEnable = false
    self.graphics.depth_stencil.front = {}
    self.graphics.depth_stencil.back = {}
    self.graphics.depth_stencil.minDepthBounds = 0.0
    self.graphics.depth_stencil.maxDepthBounds = 1.0
}

graphics_pipeline_builder_disable_depth_test :: proc(self: ^Graphics_Pipeline_Builder) {
    self.graphics.depth_stencil.depthTestEnable = false
    self.graphics.depth_stencil.depthWriteEnable = false
    self.graphics.depth_stencil.depthCompareOp = .NEVER
    self.graphics.depth_stencil.depthBoundsTestEnable = false
    self.graphics.depth_stencil.stencilTestEnable = false
    self.graphics.depth_stencil.front = {}
    self.graphics.depth_stencil.back = {}
    self.graphics.depth_stencil.minDepthBounds = 0.0
    self.graphics.depth_stencil.maxDepthBounds = 1.0
}


