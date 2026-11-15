package astro

import "core:strings"
import "core:log"
import "core:math"
import la "core:math/linalg"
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
generate_circular_sector2 :: proc(engine: ^Engine, arc_angle_degrees: f32, radius:f32, lod_zones: i32) -> (mesh_index:int, ok: bool){

    center_offset :f32 = 1 
    // base_zone_length :f32 = 50
    base_zone_density :f32 = 2 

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
    //create vertices
    index: u32 = 0
    m_zones :f32 = 0
    for z in 0..<lod_zones {
       
        m_zones += math.pow(2, f32(z))
        log.infof("M_Zones: %v", m_zones)


        zone_rad:f32 = center_offset + m_zones * micro_size
        zone_rad2:f32 = (math.pow(2, f32(z + 1)) + m_zones) * micro_size
        zone_ring_gap_size := (zone_rad2 - zone_rad) / f32(zone_ring_gaps)
        end:i32 =(z==(lod_zones - 1) ?  zone_ring_gaps + 1: zone_ring_gaps)
        for y in 0..< end{
            ring_rad: f32 = zone_rad + f32(y) * zone_ring_gap_size
            
            for x in 0..< spokes {
                spoke_angle := angle - (spoke_arc * f32(x))             
                x:f32 = ring_rad * math.cos(spoke_angle)
                y:f32 = ring_rad * math.sin(spoke_angle)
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

   return (len(engine.scene.meshes) - 1), true 
}
