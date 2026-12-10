package astro

import "core:strings"
import "core:log"
import "core:math"
import la "core:math/linalg"
import "core:fmt"

/*
    Astro uses Clockwise as the top of the mesh.
 */
Mesh_Transition_Location :: enum {
    START,
    END,
}
Mesh_Scale_Direction :: enum {
    UP,
    DOWN,
}
Resolution_Transition_Info :: struct {
    location: Mesh_Transition_Location,
    direction: Mesh_Scale_Direction,
    scale: i32,//Only linear scale factors are supported at this time
}

/*
    Trapezoid generation starts at the short edge and works up, each row gets wider and ends at the long edge.
    Only End transitions are implemented
 */
generate_trapezoid_45 :: proc (engine: ^Engine, density, inner_length, outer_length:f32, transition_info: Maybe(Resolution_Transition_Info) = nil) -> (mesh_index:i32, ok: bool){
   
    info, has_transition:= transition_info.?
    transition_scale_odd: bool = false
    transition_middle_index:i32 = 0
    if has_transition {
        assert(info.direction == .DOWN, "Trapezoid transitions only support .DOWN scaling")
        assert(info.location == .END, "Trapezoid transitions only support .END location")
        if info.scale <= 1 {
            log.warnf("Trapezoid transition has an odd scale %v. We are proceeding as if you hadn't requested a transition.", info.scale)
            has_transition = false
        }
        transition_scale_odd = (info.scale % 2 == 1)
        transition_middle_index = info.scale / 2
    }
    
    length_delta := outer_length - inner_length
    depth := length_delta / 2.0

    x_gaps := i32(math.round_f32(inner_length * density))
    y_gaps := i32(math.round_f32(depth * density))
    if x_gaps == 0 || y_gaps == 0 {
        log.errorf("Your density and size resulted in a non existent plane x: %v, y: %v", x_gaps, y_gaps)
        return -1, false
    }
    //Account for the end vertice
    x_vertices : i32 = x_gaps + 1
    y_vertices : i32 = y_gaps + 1
    total_verts : i32 = 0
    total_gaps : i32 = 0
    base_gaps := x_gaps + 1

    transition_row_verts :i32 = 0
    transition_row_gaps :i32 = 0
    for y in 0..<y_vertices {
        if y != 0 {
            total_gaps += base_gaps + ((y-1) * 2)
        }
        if has_transition && y == y_vertices - 1 {

            row_gaps:f32 = f32(x_gaps + (y * 2)) * (info.direction == .UP ? f32(info.scale) : (1.0/f32(info.scale)))

            transition_row_gaps = i32(math.round_f32(row_gaps))
            transition_row_verts = transition_row_gaps + 1
            total_verts += transition_row_verts
        }
        else {

            total_verts += x_vertices + (y * 2) 
        }
    }
    is_odd := (x_vertices % 2 == 1)
    indices:= make([dynamic]u32 )
    vertices:= make([]Vertex, total_verts)
    defer delete(indices)
    defer delete(vertices)
    x_gap := f32(inner_length) / f32(x_gaps)
    y_gap := f32(depth) / f32(y_gaps)


    //create vertices
    index: i32 = 0
    for y in 0..< y_vertices {
        row_verts := x_vertices + (y * 2)
        stride :f32 = x_gap 
        if has_transition && y == y_vertices - 1 {
            row_verts = transition_row_verts
            stride = (info.direction == .UP ? stride / f32(info.scale) : stride * f32(info.scale))
        } 
        half_row_verts :i32 = row_verts / 2
        x_start :f32 = (f32(half_row_verts)) * stride 
        half_row_padded := half_row_verts + (is_odd ? 1 : 0)
        
        for x in 0..< half_row_padded {
            x_pos := -x_start + (f32(x) * stride )
            vertex :Vertex = {
                position = {x_pos, y_gap * f32(y), 0},
                normal = {1,0,0},
                uv_x = 0.0,
                uv_y = 0.0,
                color = {0.0, 0.0, 0.0, 1.0}
            }
            vertices[index] = vertex

            //We arent at the weird middle case, we can add the mirrored vertice

            if !(is_odd && x == (half_row_padded - 1)) {
                mirrored_index : i32 = index - x + (row_verts - x - 1)
                vertex.position.x *= -1
                vertices[mirrored_index] = vertex
            }


            index += 1
        }
        index += half_row_verts
    }

    //draw triangles
    next_row_start_index :u32 = 0
    row_start_index :u32 = 0
    for y in 0..< y_gaps { 
        row_verts := x_vertices + (y * 2)
        row_gaps := row_verts - 1
        next_row_verts := x_vertices + ((y + 1) * 2)
        if has_transition && y == y_gaps - 1 {
            next_row_verts = transition_row_verts
        }

        row_start_index = (y == 0 ? 0 : next_row_start_index)
        next_row_start_index = row_start_index + u32(row_verts)
        row_index := row_start_index
        next_row_index := next_row_start_index

        is_transitioning := has_transition && y == y_gaps - 1 

        if is_transitioning {
            if info.direction == .UP {
                log.errorf("UP SCALING NOT SUPPORTED YET!!!!!!!!!!")

            } else { //.DOWN scale
                //Left dangler with transition
                for x in 0..< info.scale {
                    if x == 0 {
                        append(&indices, row_index)
                        append(&indices, next_row_index)
                        append(&indices, next_row_index + 1)

                    } else {
                        append(&indices, row_index)
                        append(&indices, next_row_index + 1)
                        append(&indices, row_index + 1)

                        row_index += 1
                    }

                }

                     //Middle transition
                for x in 0..<(row_gaps - ((info.scale - 1) * 2)) {
                    next_row_index = next_row_start_index + 1 + u32(x / info.scale)
                    relative_x := x % info.scale
                    if relative_x == transition_middle_index {
                        append(&indices, row_index + 1)
                        append(&indices, next_row_index)
                        append(&indices, next_row_index + 1)

                    }  

                    append(&indices, row_index)
                    append(&indices, (relative_x > transition_middle_index ? next_row_index + 1 : next_row_index))
                    append(&indices, row_index + 1)
                    row_index += 1
                }

                //Right dangler with transition
                next_row_index += 1
                for x in 0..< info.scale {
                    if x == info.scale - 1 {
                        append(&indices, row_index)
                        append(&indices, next_row_index)
                        append(&indices, next_row_index + 1)
                    } else {
                        append(&indices, row_index)
                        append(&indices, next_row_index)
                        append(&indices, row_index + 1)
                        row_index += 1
                    }

                }


            }

        } else {
            for x in 0..< row_gaps {

                // assert(next_row_index < u32(len(vertices)), fmt.tprintf("Trying to access vertices out of bounds: %v", next_row_index))
                // next_row_index :u32 = row_index + u32(row_verts)
                if x == 0 {
                    //Left Dangling triangle
                    append(&indices, row_index)
                    append(&indices, next_row_index)
                    append(&indices, next_row_index + 1)
                    //Right Dangler
                    append(&indices, row_index + u32(row_verts) - 1)
                    append(&indices, next_row_index + u32(next_row_verts - 2))
                    append(&indices, indices[len(indices) - 1] + 1)

                    next_row_index += 1
                }

                append(&indices, row_index)
                append(&indices, next_row_index + 1)
                append(&indices, row_index + 1)

                append(&indices, row_index)
                append(&indices, next_row_index)
                append(&indices, next_row_index + 1)

                next_row_index += 1
                row_index += 1

            }


        }
    }

    new_mesh := append_and_get_ref(&engine.scene.meshes, Mesh_Asset{})

    new_mesh.name = strings.clone("Trapezoid", engine.allocator)
    new_mesh.allocator = engine.allocator
    new_mesh.surfaces = make([dynamic]Geo_Surface, new_mesh.allocator)
    
    new_surface: Geo_Surface
    new_surface.start_index = 0
    new_surface.count = u32(len(indices))

    append(&new_mesh.surfaces, new_surface)
    new_mesh.mesh_buffers = upload_mesh(engine, indices[:], vertices[:]) or_return


   return i32(len(engine.scene.meshes) - 1), true 
}








    /*
           Top Vertices(+z)                      Bottom Vertices(-z)
              v0______v1                             v12______v13  
               |      |                                |      |        
               |      |                                |      |         
 v10 __________|      |___________ v3   v22  __________|      |___________ v15
    |        v11      v2         |          |        v23     v14         |
    |                            |          |                            |
 v9 |_________v8      v5_________| v4   v21 |________v20     v17_________| v16
               |      |                                |      |
               |      |                                |      |        
               |______|                                |______|
              v7    v6                              v19    v18
    */

generate_cross :: proc (engine: ^ Engine, meshes: ^Mesh_Asset_List, arm_width:f32=1.0, arm_length:f32=1.0, cross_depth:f32=1.0) -> (mesh_index: int, ok: bool) {

    edge_length : f32 = arm_length
    square: f32 = arm_width
    square2: f32 = square / 2.0 
    full_edge: f32 = edge_length + square2
    depth2 :f32 = cross_depth / 2.0
    
    //12 vertices per side
    vertices:= make([]Vertex, 24)  
    indices:= make([]u32, 52 * 3)

    defer delete(indices)
    defer delete(vertices)
    //6 triangles per side(12), then 24 triangles for the entire edge
    //offset

    vertices[0].position   =  {-square2, full_edge, depth2}
    vertices[1].position   =  {square2, full_edge, depth2}
    vertices[2].position   =  {square2, square2, depth2}
    vertices[3].position   =  {full_edge, square2, depth2}
    vertices[4].position   =  {full_edge, -square2, depth2}
    vertices[5].position   =  {square2, -square2, depth2}
    vertices[6].position   =  {square2, -full_edge, depth2}
    vertices[7].position   =  {-square2, -full_edge, depth2}
    vertices[8].position   =  {-square2, -square2, depth2}
    vertices[9].position   =  {-full_edge, -square2, depth2}
    vertices[10].position  =  {-full_edge, square2, depth2}
    vertices[11].position  =  {-square2, square2, depth2}

    vertices[12].position  =   {-square2, full_edge, -depth2}
    vertices[13].position  =   {square2, full_edge, -depth2}
    vertices[14].position  =   {square2, square2, -depth2}
    vertices[15].position  =   {full_edge, square2, -depth2}
    vertices[16].position  =   {full_edge, -square2, -depth2}
    vertices[17].position  =   {square2, -square2, -depth2}
    vertices[18].position  =   {square2, -full_edge, -depth2}
    vertices[19].position  =   {-square2, -full_edge, -depth2}
    vertices[20].position  =   {-square2, -square2, -depth2}
    vertices[21].position  =   {-full_edge, -square2, -depth2}
    vertices[22].position  =   {-full_edge, square2, -depth2}
    vertices[23].position  =   {-square2, square2, -depth2}

    o: f32 = 0.5

    for i in 0..<len(vertices) {
        vertices[i].normal = {0,0,0}
        vertices[i].color = {1,1,1,1}
        vertices[i].uv_x = 0
        vertices[i].uv_y = 0
    }
    //12 outer faces
    index: int = 0

    //Full edge strip
    for i in u32(0)..<12 {
        top_left, top_right, bottom_left, bottom_right: u32

        top_right = i
        top_left = (top_right + 1) % 12
        bottom_right = top_right + 12
        bottom_left = top_left + 12

        indices[index] = top_left 
        indices[index+1] = bottom_left
        indices[index+2] = top_right

        indices[index+3] = top_right
        indices[index+4] = bottom_left
        indices[index+5] = bottom_right
        index += 6
    }
    //Cross Wings
    for i in u32(0)..<4 {
        top_left, top_right, bottom_left, bottom_right: u32
        shift := i * 3
        top_left = shift
        top_right = (shift + 1) % 12
        bottom_right = (shift + 2) % 12
        if i == 0 {
            bottom_left = 11
        }
        else {
            bottom_left = shift - 1
        }
        //Top triangles, counterclockwise from this perspective
        indices[index] = top_left 
        indices[index+1] = bottom_left
        indices[index+2] = top_right

        indices[index+3] = top_right
        indices[index+4] = bottom_left
        indices[index+5] = bottom_right       
        index += 6
        
        top_left += 12
        top_right += 12
        bottom_left += 12
        bottom_right += 12

        //bottom_triangles, these one are clockwise from this perspective
        indices[index] = top_right
        indices[index+1] = bottom_right
        indices[index+2] = top_left

        indices[index+3] = top_left
        indices[index+4] = bottom_right
        indices[index+5] = bottom_left
        index += 6
    }
        //Top Center Triangles
        indices[index] = 11
        indices[index+1] = 8
        indices[index+2] = 2

        indices[index+3] = 2
        indices[index+4] = 8
        indices[index+5] = 5
        index += 6   
        //Bottom Center Triangles 
        indices[index]   = 23
        indices[index+1] = 17
        indices[index+2] = 20

        indices[index+3] = 23
        indices[index+4] = 14
        indices[index+5] = 17
        index += 6   
 
    new_mesh := append_and_get_ref(meshes, Mesh_Asset{})

    new_mesh.name = strings.clone("Cross", engine.allocator)
    new_mesh.allocator = engine.allocator
    new_mesh.surfaces = make([dynamic]Geo_Surface, engine.allocator)
    new_surface: Geo_Surface
    new_surface.start_index = 0
    new_surface.count = u32(len(indices))

    append(&new_mesh.surfaces, new_surface)
    new_mesh.mesh_buffers = upload_mesh(engine, indices[:], vertices[:]) or_return

    return (len(meshes) - 1), true
}


generate_plane :: proc (engine: ^Engine, meshes: ^Mesh_Asset_List, size_x, size_y: u32, density: f32, tile_uv_x: u32 = 1, tile_uv_y: u32 = 1) -> (mesh_index:int, ok: bool){
    x_gaps := u32(math.round_f32(f32(size_x) * density))
    y_gaps := u32(math.round_f32(f32(size_y) * density))
    if x_gaps == 0 || y_gaps == 0 {
        log.errorf("Your density and size resulted in a non existent plane x: %v, y: %v", x_gaps, y_gaps)
        return -1, false
    }
    //Account for the end vertice
    x_vertices := x_gaps + 1
    y_vertices := y_gaps + 1

    u_delta := ((f32(size_x) / f32(tile_uv_x)) / f32(x_gaps))
    v_delta := ((f32(size_y) / f32(tile_uv_y)) / f32(y_gaps))

    indices:= make([]u32, x_gaps * y_gaps * 6)
    vertices:= make([]Vertex, x_vertices * y_vertices)
    defer delete(indices)
    defer delete(vertices)
    x_gap := f32(size_x) / f32(x_gaps)
    y_gap := f32(size_y) / f32(y_gaps)


    //create vertices
    index: u32 = 0
    for y in 0..< y_vertices {
        for x in 0..< x_vertices {
            u := u_delta * f32(x)
            v := v_delta * f32(y)
            vertices[index] = {
                position = {x_gap * f32(x), y_gap * f32(y), 0},
                normal = {1,0,0},
                uv_x = u,
                uv_y = v,
                color = {(u + v) / 2.0, u, v, 1},
            }
            index += 1
        }
    }
    //draw triangles
    index = 0
    for y in 0..< y_gaps {
        for x in 0..< x_gaps {
            row_index :u32 = y * x_vertices + x
            next_row_index :u32 = (y + 1) * x_vertices + x

            indices[index] = row_index

            indices[index + 1] = next_row_index + 1
            indices[index + 2] = row_index + 1

            indices[index + 3] = row_index
            indices[index + 4] = next_row_index
            indices[index + 5] = next_row_index + 1

            index += 6

        }
    }

    new_mesh := append_and_get_ref(meshes, Mesh_Asset{})

    new_mesh.name = strings.clone("Plane", engine.allocator)
    new_mesh.allocator = engine.allocator
    new_mesh.surfaces = make([dynamic]Geo_Surface, new_mesh.allocator)
    
    new_surface: Geo_Surface
    new_surface.start_index = 0
    new_surface.count = u32(len(indices))

    append(&new_mesh.surfaces, new_surface)
    new_mesh.mesh_buffers = upload_mesh(engine, indices[:], vertices[:]) or_return


   return (len(meshes) - 1), true 
}


//Pizza slice shape
//spoke_count -> how many center spokes(not including the defeault spokes) 
//ring_count -> how many rings to split the radius into.
generate_circular_sector :: proc(engine: ^Engine, arc_angle_degrees: f32, radius:f32, spoke_count: i32, ring_count: i32) -> (mesh_index:int, ok: bool){

    assert(arc_angle_degrees > 0)
    spokes: i32 = spoke_count + 2
    spoke_gaps: i32 = spokes - 1
     
    center_offset :f32 = 1 
    sector_length := radius - center_offset
    rings :i32 = ring_count + 1
    ring_gaps: i32 = ring_count
    ring_gap_size := sector_length / f32(ring_gaps)
    arc_rads := la.to_radians(arc_angle_degrees)
    arc2 :=  arc_rads / 2
    spoke_arc : f32 = arc_rads / f32(spoke_gaps)
    angle :f32 = math.PI / 2
    angle += arc2

    indices:= make([]u32, spoke_gaps * ring_gaps * 6)
    vertices:= make([]Vertex, spokes * rings)
    defer delete(indices)
    defer delete(vertices)

     
    


    //create vertices
    index: u32 = 0
    for y in 0..< rings{
        ring_rad: f32 = center_offset + f32(y) * ring_gap_size
        for x in 0..< spokes {
            spoke_angle := angle - (spoke_arc * f32(x))             
            x:f32 = ring_rad * math.cos(spoke_angle)
            y:f32 = ring_rad * math.sin(spoke_angle)
            // log.infof("x: %v, y: %v", x, y)
            vertices[index] = {
                position = {x, y, 0},
                normal = {0,0,1},
                uv_x = 0,
                uv_y = 0,
                color = {1, 0, 0, 1},
            }
            index += 1
            
        }
    }

    //draw triangles
    index = 0
    for y in 0..< ring_gaps {
        for x in 0..< spoke_gaps {
            ring_index :u32 = u32(y * spokes + x)
            next_ring_index :u32 = u32((y + 1) * spokes + x)

            indices[index] = ring_index
            indices[index + 1] = next_ring_index + 1
            indices[index + 2] = ring_index + 1

            indices[index + 3] = ring_index
            indices[index + 4] = next_ring_index
            indices[index + 5] = next_ring_index + 1

            index += 6

        }
    }

    new_mesh := append_and_get_ref(&engine.scene.meshes, Mesh_Asset{})

    new_mesh.name = strings.clone("Plane", engine.allocator)
    new_mesh.allocator = engine.allocator
    new_mesh.surfaces = make([dynamic]Geo_Surface, new_mesh.allocator)
    
    new_surface: Geo_Surface
    new_surface.start_index = 0
    new_surface.count = u32(len(indices))

    append(&new_mesh.surfaces, new_surface)
    new_mesh.mesh_buffers = upload_mesh(engine, indices[:], vertices[:]) or_return

   return (len(engine.scene.meshes) - 1), true 
}
//Pizza slice shape
//spoke_count -> how many center spokes(not including the defeault spokes) 
//ring_count -> how many rings to split the radius into.
generate_circular_sector2 :: proc(engine: ^Engine, arc_angle_degrees: f32, radius:f32, lod_zones: i32, base_zone_density: f32 = 2) -> (mesh_index:i32, spoke_angle :f32, ok: bool){

    center_offset :f32 = 1 

    assert(arc_angle_degrees > 0)
    // assert(radius > base_zone_length, "Radius must be at least 50 meters")

    
    micro_zones :f32
    for i in 0..<lod_zones {
        micro_zones += math.pow_f32(2.0, f32(i))
    }
    micro_size := (radius - center_offset) / micro_zones

    
    //derive the spoke count and subrings for the initial zone, calculating for ~square in the middle.

    arc_rads := la.to_radians(arc_angle_degrees)


    center :f32 = center_offset + micro_size   
    base_center_arc_length := center * arc_rads 
    

    spoke_gaps: i32 = i32(math.round_f32(base_center_arc_length * base_zone_density)) 
    spokes: i32 = spoke_gaps + 1
     

    zone_ring_gaps: i32 = i32(math.round_f32(micro_size * base_zone_density)) 
    total_ring_gaps:= zone_ring_gaps * lod_zones
    total_rings :i32 = total_ring_gaps + 1
    sector_length := radius - center_offset

    arc2 :=  arc_rads / 2
    spoke_arc : f32 = arc_rads / f32(spoke_gaps)
    angle :f32 = math.PI / 2
    angle += arc2

    indices:= make([]u32, spoke_gaps * total_ring_gaps * 6)
    vertices:= make([]Vertex, spokes * total_rings)
    defer delete(indices)
    defer delete(vertices)

    is_odd: bool = spokes % 2 == 1
    spokes_half :i32 = spokes / 2
    spokes_half += (is_odd ? 1 : 0)
    //create vertices
    index: i32 = 0
    m_zones :f32 = 0
    for z in 0..<lod_zones {
        m_zones += math.pow(2, f32(z))

        zone_rad:f32 = center_offset + m_zones * micro_size
        zone_rad2:f32 = (math.pow(2, f32(z + 1)) + m_zones) * micro_size
        zone_ring_gap_size := (zone_rad2 - zone_rad) / f32(zone_ring_gaps)
        end:i32 =(z==(lod_zones - 1) ?  zone_ring_gaps + 1: zone_ring_gaps)
        for y in 0..< end{
            ring_rad: f32 = zone_rad + f32(y) * zone_ring_gap_size

            for x in 0..< spokes_half {

                spoke_angle := angle - (spoke_arc * f32(x))             
                x_pos:f32 = ring_rad * math.cos(spoke_angle)
                y_pos:f32 = ring_rad * math.sin(spoke_angle)
                vertex:Vertex = {
                    position = {x_pos, y_pos, 0},
                    normal = {0,0,1},
                    uv_x = 0,
                    uv_y = 0,
                    color = {1, 0, 0, 1},
                }
                vertices[index] = vertex
                //We arent at the weird middle case, we can add the mirrored vertice
                if !(is_odd && x == (spokes_half - 1)) {
                    mirrored_index : i32 = index + (spokes - x - x - 1)
                    vertex.position.x *= -1
                    vertices[mirrored_index] = vertex
                }
                index += 1
            }
            index += (is_odd ? spokes_half - 1 : spokes_half)
        }
    }

    //draw triangles
    index = 0
    for y in 0..< total_ring_gaps {
        for x in 0..< spoke_gaps {
            ring_index :u32 = u32(y * spokes + x)
            next_ring_index :u32 = u32((y + 1) * spokes + x)

            indices[index] = ring_index
            indices[index + 1] = next_ring_index + 1
            indices[index + 2] = ring_index + 1

            indices[index + 3] = ring_index
            indices[index + 4] = next_ring_index
            indices[index + 5] = next_ring_index + 1

            index += 6

        }
    }

    new_mesh := append_and_get_ref(&engine.scene.meshes, Mesh_Asset{})

    new_mesh.name = strings.clone("Plane", engine.allocator)
    new_mesh.allocator = engine.allocator
    new_mesh.surfaces = make([dynamic]Geo_Surface, new_mesh.allocator)
    
    new_surface: Geo_Surface
    new_surface.start_index = 0
    new_surface.count = u32(len(indices))

    append(&new_mesh.surfaces, new_surface)
    new_mesh.mesh_buffers = upload_mesh(engine, indices[:], vertices[:]) or_return

   return i32(len(engine.scene.meshes) - 1), spoke_arc, true 
}

print_triangle_indices :: proc(indices:^[dynamic]u32, index: i32 = -1) {
  
    indi := (index != -1 ? index : i32(len(indices)) - 3)
    
    log.infof("Triangle: %v, %v, %v - Index: %v, %v, %v", indices[indi], indices[indi + 1],  indices[indi + 2],indi, indi + 1, indi + 2)
}
