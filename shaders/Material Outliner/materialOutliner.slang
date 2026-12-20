#language slang 2026


import spike;

struct CoverageOutline : IMaterial
{

    [Color] [Group("Outline")] float3 inkColor = float3(0.02, 1.0, 0.08);
    [Range(0.5, 12)] [Group("Outline")] float edgeWidth = 5.8;

    [Range(4, 8)] [Group("Performance")]int neighborSamples = 4;

    Texture2D.Handle [Group("Internal Stuff")] cameraMask;
    float3 [Group("Internal Stuff")] cameraForward;
    float [Group("Internal Stuff")] halfProjection = 0.35;

    Surface surface(SurfaceInput i)
    {
        float3 ray = -i.toCamera;
        float depth = max(dot(ray, cameraForward), 0.00001);
        float3 axis = abs(cameraForward.y) < 0.98 ? float3(0, 1, 0) : float3(0, 0, 1);
        float3 cameraRight = normalize(cross(cameraForward, axis));
        float3 cameraUp = cross(cameraRight, cameraForward);

        float2 uv = 0.5 + halfProjection * float2(dot(ray, cameraRight), -dot(ray, cameraUp)) / depth;
        float2 dx = ddx(uv) * edgeWidth;
        float2 dy = ddy(uv) * edgeWidth;

        float center = cameraMask.SampleLevel(i.sampler, saturate(uv), 0).a;
        float leastCoverage = center;
        float mostCoverage = center;

        int count = clamp(neighborSamples, 4, 8);
        float angleStep = 6.28318531 / float(count);


        for (int j = 0; j < count; j++) {
            float angle = j * angleStep;
            float2 sampleUV = clamp(uv + cos(angle) * dx + sin(angle) * dy, 0.0, 1.0);
            float neighbor = cameraMask.SampleLevel(i.sampler, sampleUV, 0).a;
            leastCoverage = min(leastCoverage, neighbor);
            mostCoverage = max(mostCoverage, neighbor);
        }

        Surface s = Surface(i);
        s.baseColor = inkColor;
        s.lit = false;
        s.alpha = all(uv > 0) && all(uv < 1) ? saturate(mostCoverage - leastCoverage) : 0.0;

        return s;
    }
};
export struct Material : IMaterial = CoverageOutline;
