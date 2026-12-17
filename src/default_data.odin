package astro

import "core:log"

import vk "vendor:vulkan"
import la "core:math/linalg"


import vma "libs:vma"

engine_init_default_data :: proc(self: ^Engine) -> (ok: bool) {
    
    scene_init(&self.scene)

    camera_init(&self.scene.camera, .Orthographic, true)
   
    white := pack_unorm_4x8({1,1,1,1})
    self.white_image = create_image_from_data(self, &white, {1,1,1}, .R8G8B8A8_UNORM, {.SAMPLED}) or_return

    grey := pack_unorm_4x8({0.66,0.66,0.66,1})
    self.grey_image = create_image_from_data(self, &grey, {1,1,1}, .R8G8B8A8_UNORM, {.SAMPLED}) or_return

    black := pack_unorm_4x8({0,0,0,0})
    self.black_image = create_image_from_data(self, &black, {1,1,1}, .R8G8B8A8_UNORM, {.SAMPLED}) or_return

    magenta := pack_unorm_4x8({1,0,1,1})
    pixels: [16*16]u32
    for x in 0..<16 {
        for y in 0..<16 {
            pixels[y * 16 + x] = ((x%2) ~ (y%2)) != 0 ? magenta: black
        }
    }
    self.error_checkerboard_image = create_image_from_data(self, raw_data(pixels[:]), {16,16,1}, .R8G8B8A8_UNORM, {.SAMPLED}) or_return

    sampler_info := vk.SamplerCreateInfo {
        sType = .SAMPLER_CREATE_INFO,
        magFilter = .NEAREST,
        minFilter = .NEAREST,
    }

    check(vk.CreateSampler(self.vk_device, &sampler_info, nil, &self.default_sampler_nearest)) or_return

    deletion_queue_push(&self.main_deletion_queue, self.default_sampler_nearest)

    sampler_info.magFilter = .LINEAR
    sampler_info.minFilter = .LINEAR

    check(vk.CreateSampler(self.vk_device, &sampler_info, nil, &self.default_sampler_linear)) or_return
    deletion_queue_push(&self.main_deletion_queue, self.default_sampler_linear)




    return true
}


