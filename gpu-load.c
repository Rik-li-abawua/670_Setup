// gpu-load: keep a Vulkan GPU's 3D engine busy, with no window.
//
//   on-670 --vulkan ./gpu-load 20       20 seconds on the GTX 670
//
// It clears and scales two 2048x2048 images back and forth, 40 times per batch,
// and waits for each batch. That holds a second 3D context on the GPU for the
// whole run, next to X's, which is what context-test.sh needs. Without a window
// it doesn't depend on presenting frames through the NVIDIA X screen.
//
// Exit codes: 0 ran the whole time, 1 a Vulkan call failed, 2 no usable GPU,
// 3 the GPU didn't finish a batch within 5 s (hung), 4 device lost.
//
// Build: gcc -O2 -Wall -o gpu-load gpu-load.c -lvulkan
#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#define CHECK(call)                                                              \
    do {                                                                         \
        VkResult r_ = (call);                                                    \
        if (r_ != VK_SUCCESS && r_ != VK_INCOMPLETE) {                           \
            printf("gpu-load: %s failed (VkResult %d)\n", #call, r_);           \
            exit(r_ == VK_ERROR_DEVICE_LOST ? 4 : 1);                            \
        }                                                                        \
    } while (0)

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static uint32_t find_memory(VkPhysicalDevice pd, uint32_t bits, VkMemoryPropertyFlags want)
{
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd, &mp);
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++)
        if ((bits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want)
            return i;
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++)
        if (bits & (1u << i))
            return i;
    printf("gpu-load: no memory type fits the images\n");
    exit(1);
}

int main(int argc, char **argv)
{
    double seconds = argc > 1 ? atof(argv[1]) : 20;
    const uint32_t W = 2048, H = 2048;
    const int PER_BATCH = 40;

    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "gpu-load",
        .apiVersion = VK_API_VERSION_1_1,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance inst;
    CHECK(vkCreateInstance(&ici, NULL, &inst));

    VkPhysicalDevice pds[8];
    uint32_t n = 8;
    CHECK(vkEnumeratePhysicalDevices(inst, &n, pds));
    if (n == 0) {
        printf("gpu-load: no Vulkan GPU found\n");
        return 2;
    }
    VkPhysicalDevice pd = pds[0];
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(pd, &props);
    printf("gpu-load: device: %s\n", props.deviceName);
    fflush(stdout);

    VkQueueFamilyProperties qf[16];
    uint32_t qn = 16;
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &qn, qf);
    uint32_t family = UINT32_MAX;
    for (uint32_t i = 0; i < qn; i++) {
        if (qf[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) {
            family = i;
            break;
        }
    }
    if (family == UINT32_MAX) {
        printf("gpu-load: the GPU has no graphics queue\n");
        return 2;
    }

    float priority = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &qci,
    };
    VkDevice dev;
    CHECK(vkCreateDevice(pd, &dci, NULL, &dev));
    VkQueue queue;
    vkGetDeviceQueue(dev, family, 0, &queue);

    VkImage img[2];
    VkDeviceMemory mem[2];
    for (int i = 0; i < 2; i++) {
        VkImageCreateInfo ii = {
            .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .imageType = VK_IMAGE_TYPE_2D,
            .format = VK_FORMAT_R8G8B8A8_UNORM,
            .extent = { W, H, 1 },
            .mipLevels = 1,
            .arrayLayers = 1,
            .samples = VK_SAMPLE_COUNT_1_BIT,
            .tiling = VK_IMAGE_TILING_OPTIMAL,
            .usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        };
        CHECK(vkCreateImage(dev, &ii, NULL, &img[i]));
        VkMemoryRequirements mr;
        vkGetImageMemoryRequirements(dev, img[i], &mr);
        VkMemoryAllocateInfo mai = {
            .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
            .allocationSize = mr.size,
            .memoryTypeIndex = find_memory(pd, mr.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT),
        };
        CHECK(vkAllocateMemory(dev, &mai, NULL, &mem[i]));
        CHECK(vkBindImageMemory(dev, img[i], mem[i], 0));
    }

    VkFormatProperties fp;
    vkGetPhysicalDeviceFormatProperties(pd, VK_FORMAT_R8G8B8A8_UNORM, &fp);
    int can_blit = (fp.optimalTilingFeatures & VK_FORMAT_FEATURE_BLIT_SRC_BIT) &&
                   (fp.optimalTilingFeatures & VK_FORMAT_FEATURE_BLIT_DST_BIT);

    VkCommandPoolCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .queueFamilyIndex = family,
    };
    VkCommandPool pool;
    CHECK(vkCreateCommandPool(dev, &pci, NULL, &pool));
    VkCommandBufferAllocateInfo cai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkCommandBuffer cb;
    CHECK(vkAllocateCommandBuffers(dev, &cai, &cb));

    // One batch: put both images in GENERAL layout, then clear one and scale
    // it into the other, PER_BATCH times. Recorded once, submitted repeatedly.
    VkCommandBufferBeginInfo begin = { .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO };
    CHECK(vkBeginCommandBuffer(cb, &begin));
    VkImageSubresourceRange range = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
    VkImageMemoryBarrier to_general[2];
    for (int i = 0; i < 2; i++) {
        to_general[i] = (VkImageMemoryBarrier) {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT,
            .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout = VK_IMAGE_LAYOUT_GENERAL,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = img[i],
            .subresourceRange = range,
        };
    }
    vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         0, 0, NULL, 0, NULL, 2, to_general);
    VkMemoryBarrier step = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT,
    };
    for (int k = 0; k < PER_BATCH; k++) {
        VkImage src = img[k & 1], dst = img[(k + 1) & 1];
        VkClearColorValue color = { .float32 = { k / (float)PER_BATCH, 0.5f, 1.0f - k / (float)PER_BATCH, 1.0f } };
        vkCmdClearColorImage(cb, src, VK_IMAGE_LAYOUT_GENERAL, &color, 1, &range);
        vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             0, 1, &step, 0, NULL, 0, NULL);
        VkImageSubresourceLayers layer = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 };
        if (can_blit) {
            VkImageBlit blit = {
                .srcSubresource = layer,
                .srcOffsets = { { 0, 0, 0 }, { (int32_t)W, (int32_t)H, 1 } },
                .dstSubresource = layer,
                .dstOffsets = { { 0, 0, 0 }, { (int32_t)W / 2, (int32_t)H / 2, 1 } },
            };
            vkCmdBlitImage(cb, src, VK_IMAGE_LAYOUT_GENERAL, dst, VK_IMAGE_LAYOUT_GENERAL,
                           1, &blit, VK_FILTER_LINEAR);
        } else {
            VkImageCopy copy = {
                .srcSubresource = layer,
                .dstSubresource = layer,
                .extent = { W / 2, H / 2, 1 },
            };
            vkCmdCopyImage(cb, src, VK_IMAGE_LAYOUT_GENERAL, dst, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
        }
        vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                             0, 1, &step, 0, NULL, 0, NULL);
    }
    CHECK(vkEndCommandBuffer(cb));

    VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    VkFence fence;
    CHECK(vkCreateFence(dev, &fci, NULL, &fence));
    VkSubmitInfo submit = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &cb,
    };

    double start = now(), last = start;
    long batches = 0, last_batches = 0;
    while (now() - start < seconds) {
        CHECK(vkQueueSubmit(queue, 1, &submit, fence));
        VkResult r = vkWaitForFences(dev, 1, &fence, VK_TRUE, 5000000000ull);
        if (r == VK_TIMEOUT) {
            printf("gpu-load: the GPU didn't finish a batch within 5 s (hung) after %ld batches\n", batches);
            return 3;
        }
        if (r == VK_ERROR_DEVICE_LOST) {
            printf("gpu-load: device lost after %ld batches\n", batches);
            return 4;
        }
        CHECK(r);
        CHECK(vkResetFences(dev, 1, &fence));
        batches++;
        double t = now();
        if (t - last >= 5) {
            printf("gpu-load: %.0f s, %.1f batches/s\n", t - start, (batches - last_batches) / (t - last));
            fflush(stdout);
            last = t;
            last_batches = batches;
        }
    }
    printf("gpu-load: done, %ld batches in %.1f s (%s)\n", batches, now() - start,
           can_blit ? "clear + blit" : "clear + copy");

    vkDeviceWaitIdle(dev);
    vkDestroyFence(dev, fence, NULL);
    vkDestroyCommandPool(dev, pool, NULL);
    for (int i = 0; i < 2; i++) {
        vkDestroyImage(dev, img[i], NULL);
        vkFreeMemory(dev, mem[i], NULL);
    }
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    return 0;
}
