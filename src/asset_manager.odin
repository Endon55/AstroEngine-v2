package astro

import "core:slice"
import "core:log"
import "core:strings"
import "core:path/filepath"


//Release Mode will generate an asset manifest. Then use that to prioritize data. Debug builds will use the registration system.

Asset_Type :: enum{
    MODEL,
}
Asset :: struct {
    path: string,
    owns_key: bool,
}
Asset_Handle :: distinct u32

Asset_Manager :: struct {
    assets: [dynamic]Asset,
    asset_keys: map[string]Asset_Handle,

}

asset_manager_init :: proc(self: ^Asset_Manager) {
    self.assets = make([dynamic]Asset, GLOBALS.ENGINE_ALLOCATOR)
    self.asset_keys= make(map[string]Asset_Handle, GLOBALS.ENGINE_ALLOCATOR)
}

register_asset :: proc(file_path: string, type: Asset_Type, override_name: Maybe(string)= nil,) -> (asset: Asset_Handle) {
    asset = Asset_Handle(max(u32))
    manager : ^Asset_Manager = GLOBALS.asset_manager
    name, has_name := override_name.?  
    if name in GLOBALS.asset_manager.asset_keys{
        log.error("Asset: %v Already exists")
        return
    }
     
    engine_path, err := filepath.join({GLOBALS.game_manager.project.asset_dir, file_path}, GLOBALS.ENGINE_ALLOCATOR) 
    if err != .None {
        log.error("Failed to create the full asset path")
        return
    }

    if !has_name {
        slice_start:= strings.index(engine_path, "asset")
        if slice_start == -1 {
            log.error("Assets arent in the file path????????")
            return
        }
        slice_start += len("assets/")
        slice_end := strings.index(engine_path[slice_start:], ".") 
        if slice_end == -1 {
            name = engine_path[slice_start:]
        } else {
            name = engine_path[slice_start:slice_end - 1 + slice_start]
        }
        
    } else {
        name = strings.clone(name, GLOBALS.ENGINE_ALLOCATOR)
    }
    idx: u32 = append_and_get_idx(&manager.assets, Asset{
        path = engine_path,
        owns_key = has_name,
    }
)
    asset = Asset_Handle(idx)
    manager.asset_keys[name] = asset

    return asset 
}



asset_manager_destroy :: proc(self: ^Asset_Manager) {

   for key, value in self.asset_keys {
        if self.assets[value].owns_key {
            delete(key, GLOBALS.ENGINE_ALLOCATOR)
        }
   } 
    delete(self.asset_keys)
    for i in 0..<len(self.assets) {
        delete(self.assets[i].path)
    }
    delete(self.assets)
}
