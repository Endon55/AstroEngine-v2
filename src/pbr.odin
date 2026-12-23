package astro

import "core:log"

import vk "vendor:vulkan"

PBR_Handler :: struct {

    pipeline:Shader_Pipeline, 


}




PBR_Data :: struct {

    


}


pbr_init :: proc(self:^PBR_Handler) -> (ok:bool) {
    
    vertex := shader_manager_get_shader("engine/default.vert.slang") or_return
    fragment := shader_manager_get_shader("engine/default.frag.slang") or_return
    
    builder: Graphics_Pipeline_Builder 
    graphics_pipeline_builder_init(&builder)
    graphics_pipeline_builder_set_shaders(&builder, Render_Shaders{vertex = vertex, fragment = fragment})
    graphics_pipeline_builder_set_polygon_mode(&builder, .FILL)
    graphics_pipeline_builder_set_cull_mode(&builder, vk.CullModeFlags_NONE, .CLOCKWISE)
    graphics_pipeline_builder_set_multisampling_none(&builder)
    graphics_pipeline_builder_enable_blending_alphablend(&builder)
    graphics_pipeline_builder_enable_depth_test(&builder, true, .GREATER_OR_EQUAL)
    graphics_pipeline_builder_set_attachment_formats_default(&builder)

    self.pipeline = graphics_pipeline_builder_build(&builder) or_return


    return true
}


pbr_destroy :: proc(self:^PBR_Handler) {
    shader_pipeline_destroy(&self.pipeline)
}
