package astro

import la "core:math/linalg"
import "core:strings"
import vk "vendor:vulkan"

NO_MESH :: max(u32)
NO_MATERIAL :: max(u32)
NO_NAME :: max(u32)

Render_Object :: struct {
    index_count: u32,
    first_index: u32,
    index_buffer: vk.Buffer,
    material: u32,
    transform: la.Matrix4f32,
    vertex_buffer_address: vk.DeviceAddress,
}

Draw_Context :: struct {
    opaque_surfaces: [dynamic]Render_Object
}

Hierarchy :: struct {
    parent: i32, // -1 means no parent
    first_child: i32, //-1 means no children
    next_sibling: i32, //-1 means no siblings, otherwise next sibling in level
    last_sibling: i32, //-1 means no siblings, otherwise index to last sibling
    level: i32 // Depth in hierarchy, root = 0
}

INIT_FUNC   :: #type proc(node_index: u32, scene: ^Scene, engine: ^Engine)->(ok:bool)
DRAW_FUNC   :: #type proc(node_index: u32, scene: ^Scene, engine: ^Engine)->(ok:bool)
DEINIT_FUNC :: #type proc(node_index: u32, scene: ^Scene, engine: ^Engine)->(ok:bool)

SCENE_INIT_FUNC :: #type proc(self: ^Scene, engine: ^Engine) ->(ok:bool)
SCENE_DRAW_FUNC :: #type proc(self: ^Scene, engine: ^Engine, cmd: vk.CommandBuffer) ->(ok:bool)

Scene :: struct {
    camera: Camera,

    local_transforms: [dynamic] la.Matrix4f32,
    world_transforms: [dynamic] la.Matrix4f32,
    
    hierarchy: [dynamic] Hierarchy,

    mesh_for_node: [dynamic] u32,
    material_for_node: [dynamic] u32,
    name_for_node: [dynamic] u32,
    node_names: [dynamic] string,
    materials: [dynamic] Material_Instance,

    meshes: Mesh_Asset_List,

    init_func_scene: SCENE_INIT_FUNC,
    draw_func_scene: SCENE_DRAW_FUNC,
    deinit_func_scene: SCENE_INIT_FUNC,
    scene_data_ptr: rawptr,
    scene_gpu_data: ^GPU_Scene_Data,
    wireframe_mode: bool,
}

scene_init :: proc(scene: ^Scene, init_func: SCENE_INIT_FUNC = nil, draw_func: SCENE_DRAW_FUNC = nil, deinit_func: SCENE_INIT_FUNC = nil, allocator := context.allocator) {
    context.allocator = allocator
    scene.local_transforms = make([dynamic]la.Matrix4f32)
    scene.world_transforms = make([dynamic]la.Matrix4f32)
    scene.hierarchy = make([dynamic]Hierarchy)
    scene.mesh_for_node = make([dynamic]u32)
    scene.material_for_node = make([dynamic]u32)
    scene.name_for_node = make([dynamic]u32)
    scene.node_names = make([dynamic]string)
    scene.materials = make([dynamic]Material_Instance)
    scene.meshes = make([dynamic]Mesh_Asset)
}

scene_add_mesh_node :: proc(
    scene: ^Scene,
    #any_int parent: i32,
    #any_int mesh_index,
    material_index:u32,
    name: string = "",
) -> i32 {

    level := parent > -1 ? scene.hierarchy[parent].level + 1 : 0
    node := scene_add_node(scene, parent, level)

    scene.mesh_for_node[node] = mesh_index
    scene.material_for_node[node] = material_index

    if len(name) > 0 {
        // Callers in game.so pass literals that live in the library and dangle after a hot reload.
        name_idx := append_and_get_idx(&scene.node_names, strings.clone(name, GLOBALS.ENGINE_ALLOCATOR))
        scene.name_for_node[u32(node)] = name_idx
    }

    return node
}

update_transforms :: proc(scene: ^Scene, #any_int node_index: i32) {

    node := scene.hierarchy[node_index]
    parent := node.parent

    if parent > -1 {
        scene.world_transforms[node_index] = la.matrix_mul(
            scene.world_transforms[parent],
            scene.local_transforms[node_index],
        )
    } else {
        scene.world_transforms[node_index] = scene.local_transforms[node_index]
    }

    child := node.first_child
    for child != -1 {
        update_transforms(scene, child)
        child = scene.hierarchy[child].next_sibling
    }
}

//updates all root nodes, which recursively update thier own children
update_all_transforms :: proc(scene: ^Scene) {
    for &node, i in scene.hierarchy {
        if node.parent == -1 {
            update_transforms(scene, i)
        }
    }
}

scene_draw_node :: proc(scene: ^Scene, #any_int node_index: i32, ctx: ^Draw_Context) {

    node_matrix := la.matrix_mul(
                     scene.local_transforms[node_index],
                     scene.world_transforms[node_index],
                 )
    if scene.mesh_for_node[node_index] != NO_MESH {
        mesh_index := scene.mesh_for_node[node_index]
        mesh := &scene.meshes[mesh_index]

        for &surface in mesh.surfaces {
            material_index := surface.material_index
            if scene.material_for_node[node_index] != NO_MATERIAL {
                material_index = scene.material_for_node[node_index]
            }

            def := Render_Object {
                index_count = surface.count,
                first_index = surface.start_index,
                index_buffer = mesh.mesh_buffers.index_buffer.buffer,
                material = material_index,
                transform = node_matrix,
                vertex_buffer_address = mesh.mesh_buffers.vertex_buffer_address,
            }

            append(&ctx.opaque_surfaces, def)
        }
    }
    
    child := scene.hierarchy[node_index].first_child
    for child != -1 {
        scene_draw_node(scene, child, ctx)
        child = scene.hierarchy[child].next_sibling
    }

}

scene_get_node_name :: proc(self:^Scene, #any_int node: i32) -> string {
    name_idx := self.name_for_node[u32(node)]
    if name_idx == NO_NAME {
        return ""
    }
    return self.node_names[name_idx]
}

// Free scene resources.
scene_deinit :: proc(scene: ^Scene, allocator := context.allocator) {
    context.allocator = allocator
    delete(scene.local_transforms)
    delete(scene.world_transforms)
    delete(scene.hierarchy)
    delete(scene.mesh_for_node)
    delete(scene.material_for_node)
    for name in scene.node_names{
        delete(name)
    }
    delete(scene.name_for_node)
    delete(scene.node_names)
    delete(scene.materials)
    delete(scene.meshes)
}

scene_add_node :: proc(scene: ^Scene, #any_int parent, level: i32) -> i32 {

    node := i32(len(scene.hierarchy))
    
    append(&scene.local_transforms, la.MATRIX4F32_IDENTITY)
    append(&scene.world_transforms, la.MATRIX4F32_IDENTITY)
    
    append(&scene.name_for_node, NO_NAME)
    append(&scene.mesh_for_node, NO_MESH)
    append(&scene.material_for_node, NO_MATERIAL)

    new_hierarchy := Hierarchy {
        parent = parent,
        first_child = -1,
        next_sibling = -1,
        last_sibling = -1,
        level = level,
    }
    append(&scene.hierarchy, new_hierarchy)

    if parent > -1 {
        first_child := scene.hierarchy[parent].first_child

        if first_child == -1 {
            scene.hierarchy[parent].first_child = node
            scene.hierarchy[parent].last_sibling = node
        } else {

            last_sibling := scene.hierarchy[first_child].last_sibling
            if last_sibling > -1 {
                scene.hierarchy[last_sibling].next_sibling = node
            } else {
                dest := first_child
                for scene.hierarchy[dest].next_sibling != -1 {
                    dest = scene.hierarchy[dest].next_sibling
                }
                scene.hierarchy[dest].next_sibling = node
            }
            scene.hierarchy[first_child].last_sibling = node
        }
    }

    return node
}



