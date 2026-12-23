package astro

import "core:log"

import vk "vendor:vulkan"

PBR_Flags :: distinct bit_set[PBR_Flag; Flags]

PBR_Flag :: enum Flags {
    
}

PBR :: struct {

    pipeline:Shader_Pipeline, 


}

Material :: struct {


    flags : PBR_Flags, 
}





pbr_init :: proc(self:^PBR) -> (ok:bool) {
    
    vertex := shader_manager_get_shader("default.vert") or_return
    fragment := shader_manager_get_shader("default.frag") or_return
    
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

pbr_bind :: proc(info: ^Render_Info_PBR, ctx: ^Render_Context) {
    self:= GLOBALS.pbr
    //Some algo to pick the right function
    shader_pipeline_bind(&self.pipeline, ctx)

}


pbr_destroy :: proc(self:^PBR) {
    shader_pipeline_destroy(&self.pipeline)
}
