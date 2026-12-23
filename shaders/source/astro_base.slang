struct Vertex
{
    float3 position;
    float uv_x;
    float3 normal;
    float uv_y;
    float4 color;
};

struct PushConstants
{
    float4x4 render_matrix;
    Vertex *vertex_buffer;
};


[vk_push_constant]
PushConstants push_constants;

[[vk_binding(0, 0)]]
Texture2DArray images[];

[[vk_binding(1, 0)]]
SamplerState samplers[];


