package astro

import "base:intrinsics"
import "core:log"

Entity_Collection :: struct {
    archetypes: map[string]Entity_Archetype,
}
Entity_Archetype :: struct {
    type: typeid,
    update: proc(entities: rawptr, dt:f32),
    entities: rawptr,
    render_info: Render_Info,
}

Entity :: struct {
    id: uint,
    transform: Transform,
}



// update_scene :: proc(self:^Scene2) {
//     for i in 0..<len(self.archetypes) -1 {
//         archetype := &self.archetypes[i]
//         archetype.update(archetype.entities, 1.0) 
//     }
// }
//

register_entity_archetype :: proc(scene:^Scene, 
    update_func: proc(entities: $S/#soa[dynamic]$T, dt:f32), render_info : Render_Info = nil) where intrinsics.type_is_subtype_of(T, Entity){
    if scene.entity_types == nil {
        scene.entity_types = make([dynamic]Entity_Archetype)
    }
    type:= append_and_get_ref(&scene.entity_types, Entity_Archetype{}) 

    soa_ptr := new(#soa[dynamic]T)
    soa_ptr^ = make(#soa[dynamic]T)
    type.entities = rawptr(soa_ptr)
    type.update = cast(proc(entities: rawptr, dt:f32))update_func
    type.type = T 
    type.render_info = render_info
}

scene_spawn_entity :: proc(scene:^Scene, entity:$T) ->(ok:bool) {

    for &archetype in scene.entity_types{
        if archetype.type == T {
            entities :^#soa[dynamic]T = cast(^#soa[dynamic]T)archetype.entities

            append(entities, entity)
            return true
        }
        log.warnf("No entity archetype for: %v", type_info_of(T))
        return false
    }
    return true
}
