{*******************************************************************************
  uDataSetVulkanFilter.pas v1.0
  Author:  Lara Miriam Tamy Reschke / LaMitaOne

  Headless Vulkan 1.1+ Compute Shader filter for standard Delphi TDataSet
  components (TFDMemTable, TFDQuery, TClientDataSet, etc.).
  Performs parallel range, category, and 16-char substring searches across
  millions of rows in VRAM within a few milliseconds.

  ZERO external dependencies:
    - vulkan-1.dll is loaded dynamically via LoadLibrary + vkGetInstanceProcAddr
      / vkGetDeviceProcAddr; only the minimal Vulkan 1.1 structs, constants and
      function types needed for headless compute are declared here.
    - The GLSL 450 compute shader is embedded BOTH as source (for an optional
      runtime shaderc_shared.dll fallback if present) AND as a pre-compiled
      SPIR-V binary, so no external tools or files are required at runtime.
    - No surface/swapchain/window is created: fully headless.

  Ported 1:1 from uDataSetGPUFilter.pas (OpenGL 4.3); the public API and the
  32-byte TGPUDataRow record are unchanged, so this unit is a drop-in
  replacement: swap the uses clause and the class name.

  Win64 today; the loading layer is plain POSIX-friendly code (dlopen path is
  provided for Linux/Android portability later; record layout is identical).
*******************************************************************************}
unit uDataSetVulkanFilter;

interface

uses
  Winapi.Windows, System.SysUtils, System.Classes, Data.DB;

{$IFDEF MSWINDOWS}
  {$DEFINE VK_WIN}
{$ENDIF}

type

  { ============ minimal Vulkan 1.1 handle types (C-ABI correct) =========== }
  // DISPATCHABLE handles (VkInstance, VkPhysicalDevice, VkDevice, VkQueue,
  // VkCommandBuffer) are pointers in the C ABI: THandle / NativeUInt, 4 bytes
  // on Win32 and 8 bytes on Win64.
  // NON-DISPATCHABLE handles are opaque 64-bit values in the C ABI (UINT64
  // on every platform, INCLUDING 32-bit: VkBuffer, VkDeviceMemory,
  // VkDescriptorSet, VkDescriptorPool, VkDescriptorSetLayout,
  // VkPipelineLayout, VkPipeline, VkShaderModule, VkCommandPool). Declaring
  // them UInt64 keeps the unit ABI-correct and warning-free on Win32+Win64.
  VkInstance = THandle;

  VkPhysicalDevice = THandle;

  VkDevice = THandle;

  VkQueue = THandle;

  VkCommandBuffer = THandle;

  VkBuffer = UInt64;

  VkDeviceMemory = UInt64;

  VkDescriptorSet = UInt64;

  VkDescriptorPool = UInt64;

  VkDescriptorSetLayout = UInt64;

  VkPipelineLayout = UInt64;

  VkPipeline = UInt64;

  VkShaderModule = UInt64;

  VkCommandPool = UInt64;

  PInt32 = ^Int32;

  PVkVoid = Pointer;

  VkBool32 = UInt32;

  { ===================== Vulkan function pointers ========================= }
  VkResult = Int32;

  PVkInstance = ^VkInstance;

  PVkDevice = ^VkDevice;

  PVkQueue = ^VkQueue;

  PVkBuffer = ^VkBuffer;

  PVkDeviceMemory = ^VkDeviceMemory;

  PVkDescriptorSetLayout = ^VkDescriptorSetLayout;

  PVkDescriptorPool = ^VkDescriptorPool;

  PVkDescriptorSet = ^VkDescriptorSet;

  PVkPipelineLayout = ^VkPipelineLayout;

  PVkShaderModule = ^VkShaderModule;

  PVkPipeline = ^VkPipeline;

  PVkCommandPool = ^VkCommandPool;

  PVkCommandBuffer = ^VkCommandBuffer;

  PVkPhysicalDevice = ^VkPhysicalDevice;

  TvkGetInstanceProcAddrFunc = function(instance: VkInstance; const pName: MarshaledAString): Pointer; stdcall;

  TvkGetDeviceProcAddrFunc = function(device: VkDevice; const pName: MarshaledAString): Pointer; stdcall;

  TvkEnumeratePhysicalDevicesFunc = function(instance: VkInstance; pPhysicalDeviceCount: PUInt32; pPhysicalDevices: PVkPhysicalDevice): VkResult; stdcall;

  TvkGetPhysicalDevicePropertiesFunc = procedure(physicalDevice: VkPhysicalDevice; pProperties: Pointer); stdcall;

  TvkGetPhysicalDeviceQueueFamilyPropertiesFunc = procedure(physicalDevice: VkPhysicalDevice; pQueueFamilyPropertyCount: PUInt32; pQueueFamilyProperties: Pointer); stdcall;

  TvkGetPhysicalDeviceMemoryPropertiesFunc = procedure(physicalDevice: VkPhysicalDevice; pMemoryProperties: Pointer); stdcall;

  TvkCreateInstanceFunc = function(const pCreateInfo: Pointer; pAllocator: Pointer; pInstance: PVkInstance): VkResult; stdcall;

  TvkCreateDeviceFunc = function(physicalDevice: VkPhysicalDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pDevice: PVkDevice): VkResult; stdcall;

  TvkGetDeviceQueueFunc = procedure(device: VkDevice; queueFamilyIndex: UInt32; queueIndex: UInt32; pQueue: PVkQueue); stdcall;

  TvkCreateBufferFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pBuffer: PVkBuffer): VkResult; stdcall;

  TvkDestroyBufferFunc = procedure(device: VkDevice; buffer: VkBuffer; pAllocator: Pointer); stdcall;

  TvkAllocateMemoryFunc = function(device: VkDevice; const pAllocateInfo: Pointer; pAllocator: Pointer; pMemory: PVkDeviceMemory): VkResult; stdcall;

  TvkFreeMemoryFunc = procedure(device: VkDevice; memory: VkDeviceMemory; pAllocator: Pointer); stdcall;

  TvkGetBufferMemoryRequirementsFunc = procedure(device: VkDevice; buffer: VkBuffer; pMemoryRequirements: Pointer); stdcall;

  TvkBindBufferMemoryFunc = function(device: VkDevice; buffer: VkBuffer; memory: VkDeviceMemory; memoryOffset: UInt64): VkResult; stdcall;

  TvkMapMemoryFunc = function(device: VkDevice; memory: VkDeviceMemory; offset: UInt64; size: UInt64; flags: UInt32; ppData: PPointer): VkResult; stdcall;

  TvkUnmapMemoryFunc = procedure(device: VkDevice; memory: VkDeviceMemory); stdcall;

  TvkCreateDescriptorSetLayoutFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pSetLayout: PVkDescriptorSetLayout): VkResult; stdcall;

  TvkDestroyDescriptorSetLayoutFunc = procedure(device: VkDevice; descriptorSetLayout: VkDescriptorSetLayout; pAllocator: Pointer); stdcall;

  TvkCreateDescriptorPoolFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pDescriptorPool: PVkDescriptorPool): VkResult; stdcall;

  TvkDestroyDescriptorPoolFunc = procedure(device: VkDevice; descriptorPool: VkDescriptorPool; pAllocator: Pointer); stdcall;

  TvkAllocateDescriptorSetsFunc = function(device: VkDevice; const pAllocateInfo: Pointer; pDescriptorSets: PVkDescriptorSet): VkResult; stdcall;

  TvkUpdateDescriptorSetsFunc = procedure(device: VkDevice; descriptorWriteCount: UInt32; pDescriptorWrites: Pointer; descriptorCopyCount: UInt32; pDescriptorCopies: Pointer); stdcall;

  TvkCreatePipelineLayoutFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pPipelineLayout: PVkPipelineLayout): VkResult; stdcall;

  TvkDestroyPipelineLayoutFunc = procedure(device: VkDevice; pipelineLayout: VkPipelineLayout; pAllocator: Pointer); stdcall;

  TvkCreateShaderModuleFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pShaderModule: PVkShaderModule): VkResult; stdcall;

  TvkDestroyShaderModuleFunc = procedure(device: VkDevice; shaderModule: VkShaderModule; pAllocator: Pointer); stdcall;

  TvkCreateComputePipelinesFunc = function(device: VkDevice; pipelineCache: VkPipeline; createInfoCount: UInt32; const pCreateInfos: Pointer; pAllocator: Pointer; pPipelines: PVkPipeline): VkResult; stdcall;

  TvkDestroyPipelineFunc = procedure(device: VkDevice; pipeline: VkPipeline; pAllocator: Pointer); stdcall;

  TvkCreateCommandPoolFunc = function(device: VkDevice; const pCreateInfo: Pointer; pAllocator: Pointer; pCommandPool: PVkCommandPool): VkResult; stdcall;

  TvkDestroyCommandPoolFunc = procedure(device: VkDevice; commandPool: VkCommandPool; pAllocator: Pointer); stdcall;

  TvkAllocateCommandBuffersFunc = function(device: VkDevice; const pAllocateInfo: Pointer; pCommandBuffers: PVkCommandBuffer): VkResult; stdcall;

  TvkBeginCommandBufferFunc = function(commandBuffer: VkCommandBuffer; const pBeginInfo: Pointer): VkResult; stdcall;

  TvkEndCommandBufferFunc = function(commandBuffer: VkCommandBuffer): VkResult; stdcall;

  TvkResetCommandBufferFunc = function(commandBuffer: VkCommandBuffer; flags: UInt32): VkResult; stdcall;

  TvkCmdBindPipelineFunc = procedure(commandBuffer: VkCommandBuffer; pipelineBindPoint: UInt32; pipeline: VkPipeline); stdcall;

  TvkCmdBindDescriptorSetsFunc = procedure(commandBuffer: VkCommandBuffer; pipelineBindPoint: UInt32; layout: VkPipelineLayout; firstSet: UInt32; descriptorSetCount: UInt32; const pDescriptorSets: PVkDescriptorSet; dynamicOffsetCount: UInt32; const pDynamicOffsets: PUInt32); stdcall;

  TvkCmdPushConstantsFunc = procedure(commandBuffer: VkCommandBuffer; layout: VkPipelineLayout; stageFlags: UInt32; offset: UInt32; size: UInt32; const pValues: Pointer); stdcall;

  TvkCmdDispatchFunc = procedure(commandBuffer: VkCommandBuffer; groupCountX: UInt32; groupCountY: UInt32; groupCountZ: UInt32); stdcall;

  TvkQueueSubmitFunc = function(queue: VkQueue; submitCount: UInt32; const pSubmits: Pointer; fence: VkPipeline): VkResult; stdcall;

  TvkQueueWaitIdleFunc = function(queue: VkQueue): VkResult; stdcall;

  TvkDestroyDeviceFunc = procedure(device: VkDevice; pAllocator: Pointer); stdcall;

  TvkDestroyInstanceFunc = procedure(instance: VkInstance; pAllocator: Pointer); stdcall;


  { Resolved Vulkan entry points, one table per filter instance (see
    implementation): device-level pointers returned by vkGetDeviceProcAddr
    are only valid for the device they were queried from. }
  TVulkanProcs = record
    vkCreateInstance: TvkCreateInstanceFunc;
    vkEnumeratePhysicalDevices: TvkEnumeratePhysicalDevicesFunc;
    vkGetPhysicalDeviceProperties: TvkGetPhysicalDevicePropertiesFunc;
    vkGetPhysicalDeviceQueueFamilyProperties: TvkGetPhysicalDeviceQueueFamilyPropertiesFunc;
    vkGetPhysicalDeviceMemoryProperties: TvkGetPhysicalDeviceMemoryPropertiesFunc;
    vkCreateDevice: TvkCreateDeviceFunc;
    vkGetDeviceProcAddr: TvkGetDeviceProcAddrFunc;
    vkDestroyInstance: TvkDestroyInstanceFunc;
    vkDestroyDevice: TvkDestroyDeviceFunc;
    vkGetDeviceQueue: TvkGetDeviceQueueFunc;
    vkCreateBuffer: TvkCreateBufferFunc;
    vkDestroyBuffer: TvkDestroyBufferFunc;
    vkAllocateMemory: TvkAllocateMemoryFunc;
    vkFreeMemory: TvkFreeMemoryFunc;
    vkGetBufferMemoryRequirements: TvkGetBufferMemoryRequirementsFunc;
    vkBindBufferMemory: TvkBindBufferMemoryFunc;
    vkMapMemory: TvkMapMemoryFunc;
    vkUnmapMemory: TvkUnmapMemoryFunc;
    vkCreateDescriptorSetLayout: TvkCreateDescriptorSetLayoutFunc;
    vkDestroyDescriptorSetLayout: TvkDestroyDescriptorSetLayoutFunc;
    vkCreateDescriptorPool: TvkCreateDescriptorPoolFunc;
    vkDestroyDescriptorPool: TvkDestroyDescriptorPoolFunc;
    vkAllocateDescriptorSets: TvkAllocateDescriptorSetsFunc;
    vkUpdateDescriptorSets: TvkUpdateDescriptorSetsFunc;
    vkCreatePipelineLayout: TvkCreatePipelineLayoutFunc;
    vkDestroyPipelineLayout: TvkDestroyPipelineLayoutFunc;
    vkCreateShaderModule: TvkCreateShaderModuleFunc;
    vkDestroyShaderModule: TvkDestroyShaderModuleFunc;
    vkCreateComputePipelines: TvkCreateComputePipelinesFunc;
    vkDestroyPipeline: TvkDestroyPipelineFunc;
    vkCreateCommandPool: TvkCreateCommandPoolFunc;
    vkDestroyCommandPool: TvkDestroyCommandPoolFunc;
    vkAllocateCommandBuffers: TvkAllocateCommandBuffersFunc;
    vkBeginCommandBuffer: TvkBeginCommandBufferFunc;
    vkEndCommandBuffer: TvkEndCommandBufferFunc;
    vkResetCommandBuffer: TvkResetCommandBufferFunc;
    vkCmdBindPipeline: TvkCmdBindPipelineFunc;
    vkCmdBindDescriptorSets: TvkCmdBindDescriptorSetsFunc;
    vkCmdPushConstants: TvkCmdPushConstantsFunc;
    vkCmdDispatch: TvkCmdDispatchFunc;
    vkQueueSubmit: TvkQueueSubmitFunc;
    vkQueueWaitIdle: TvkQueueWaitIdleFunc;
  end;

  { Strictly 32 bytes (struct DataRow in GLSL std430 layout, ArrayStride 32).
    MUST NOT be re-ordered or enlarged without updating the shader struct. }
  TGPUDataRow = packed record
    RecNo: Int32;                         // 4 bytes: 1-based row index in DataSet
    Category: Int32;                      // 4 bytes: Category ID
    Amount: Single;                       // 4 bytes: Numeric value / amount
    Reserved: Int32;                      // 4 bytes: Padding to 16-byte boundary
    TextPack0: UInt32;                    // 4 bytes: Uppercase ASCII chars 1..4
    TextPack1: UInt32;                    // 4 bytes: Uppercase ASCII chars 5..8
    TextPack2: UInt32;                    // 4 bytes: Uppercase ASCII chars 9..12
    TextPack3: UInt32;                    // 4 bytes: Uppercase ASCII chars 13..16
  end;

  PGPUDataRow = ^TGPUDataRow;

  TDataSetVulkanFilter = class
  private
    FInitialized: Boolean;
    FVulkanLoaded: Boolean;
    FProcs: TVulkanProcs;   // per-instance resolved Vulkan entry points

    // Vulkan object handles
    FInstance: VkInstance;
    FPhysicalDevice: VkPhysicalDevice;
    FDevice: VkDevice;
    FQueue: VkQueue;
    FQueueFamily: UInt32;
    FCommandPool: VkCommandPool;
    FCommandBuffer: VkCommandBuffer;

    // Shader + pipeline objects
    FShaderModule: VkShaderModule;
    FDescriptorSetLayout: VkDescriptorSetLayout;
    FDescriptorPool: VkDescriptorPool;
    FDescriptorSet: VkDescriptorSet;
    FPipelineLayout: VkPipelineLayout;
    FPipeline: VkPipeline;

    // Storage buffers: Input (binding 0), Output (binding 1), Counter (binding 2)
    FInputBuffer: VkBuffer;
    FInputMemory: VkDeviceMemory;
    FInputMapped: Pointer;
    FOutputBuffer: VkBuffer;
    FOutputMemory: VkDeviceMemory;
    FOutputMapped: Pointer;
    FCounterBuffer: VkBuffer;
    FCounterMemory: VkDeviceMemory;
    FCounterMapped: Pointer;

    FRowCount: Integer;
    FMaxResults: Integer;

    procedure LoadVulkanLibrary;
    procedure InitVulkan;
    procedure CreatePipelineObjects;
    procedure CreateBuffers;
    procedure CleanupVulkan;
    procedure RebindInputDescriptor;
    function VkDeviceProc(ADevice: VkDevice; const AName: AnsiString): Pointer;
    class procedure PackText16(const AText: string; out P0, P1, P2, P3: UInt32); static;
    function CompileShaderViaShaderc: TBytes;  // optional runtime fallback
  public
    constructor Create(AMaxResults: Integer = 50000);
    destructor Destroy; override;

    // Reads all records from a TDataSet once and uploads them into GPU VRAM
    procedure Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);

    // Filters all uploaded rows in parallel on the GPU and returns matching row indices
    function Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;

    property IsReady: Boolean read FInitialized;
    property RowCount: Integer read FRowCount;
    property MaxResults: Integer read FMaxResults;
  end;

implementation

const
  { ===================== minimal Vulkan 1.1 constants ===================== }
  VK_API_VERSION_1_1 = UInt32($00401000); // VK_MAKE_VERSION(1,1,0)

  // structure types (VkStructureType)
  VK_STRUCTURE_TYPE_APPLICATION_INFO = 0;
  VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO = 1;
  VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO = 2;
  VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO = 3;
  VK_STRUCTURE_TYPE_SUBMIT_INFO = 4;
  VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO = 5;
  VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO = 12;
  VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO = 16;
  VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO = 18;
  VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO = 30;
  VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO = 29;
  VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO = 32;
  VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO = 33;
  VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO = 34;
  VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET = 35;
  VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO = 39;
  VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO = 40;
  VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO = 42;

  // flags / enums
  VK_QUEUE_COMPUTE_BIT = $00000002;
  VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT = $00000001;
  VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT = $00000002;
  VK_MEMORY_PROPERTY_HOST_COHERENT_BIT = $00000004;
  VK_BUFFER_USAGE_STORAGE_BUFFER_BIT = $00000020;
  VK_DESCRIPTOR_TYPE_STORAGE_BUFFER = 7;
  VK_SHADER_STAGE_COMPUTE_BIT = $00000020;
  VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT = $00000002;
  VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT = $00000001;
  VK_PIPELINE_BIND_POINT_COMPUTE = 1;
  VK_COMMAND_BUFFER_LEVEL_PRIMARY = 1;
  VK_SHARING_MODE_EXCLUSIVE = 0;
  VK_WHOLE_SIZE = High(UInt64);

  // results
  VK_SUCCESS = 0;

  // loader / shaderc DLL names
  VULKAN_DLL = 'vulkan-1.dll';
  SHADERC_DLL = 'shaderc_shared.dll';

type
  // NOTE: every struct below is ZEROED with FillChar before use, and the only
  // fields ever written are the ones listed, so the unused tail of each
  // declared record is irrelevant to binary compatibility. Declaring full
  // official structs would add hundreds of lines with no benefit.

  { Application info: 48 bytes on Win64 }
  TVkApplicationInfo = record
    sType: Int32;                          // 0
    pNext: PVkVoid;                        // 8
    pApplicationName: PAnsiChar;           // 16
    applicationVersion: UInt32;             // 24
    pEngineName: PAnsiChar;                // 32
    engineVersion: UInt32;                  // 40
    apiVersion: UInt32;                     // 44
  end;

  { Instance create info: 64 bytes on Win64 }
  TVkInstanceCreateInfo = record
    sType: Int32;                          // 0
    pNext: PVkVoid;                        // 8
    flags: UInt32;                          // 16
    pApplicationInfo: ^TVkApplicationInfo; // 24
    enabledLayerCount: UInt32;              // 32
    ppEnabledLayerNames: Pointer;          // 40
    enabledExtensionCount: UInt32;          // 48
    ppEnabledExtensionNames: Pointer;      // 56
  end;

  { Queue family properties: we only read queueFlags + queueCount }
  TVkQueueFamilyProperties = record
    queueFlags: UInt32;     // 0
    queueCount: UInt32;     // 4
    timestampValidBits: UInt32; // 8
    minImageTransferGranularityX: UInt32; // 12
    minImageTransferGranularityY: UInt32; // 16
    minImageTransferGranularityZ: UInt32; // 20
  end;

  { Physical device limits: we only need nothing from it; declared minimal }
  { Physical device properties. The official C struct is 824 bytes
    (deviceName[256] is followed by pipelineCacheUUID[16] + VkPhysicalDeviceLimits
    + sparseProperties). We never pass this struct TO Vulkan - it is an OUT
    param that vkGetPhysicalDeviceProperties WRITES - so a 1028-byte buffer
    is more than enough; only apiVersion and deviceName are read here. }
  TVkPhysicalDeviceProperties = record
    apiVersion: UInt32;                       // 0
    driverVersion: UInt32;                    // 4
    vendorID: UInt32;                         // 8
    deviceID: UInt32;                         // 12
    deviceType: UInt32;                       // 16
    reserved0: UInt32;                        // 20
    deviceName: array[0..255] of AnsiChar;    // 24..279
    pad: array[0..747] of Byte;               // 280..1027 (pipelineCacheUUID, limits, sparse); official size 824
  end;

  TVkMemoryType = record
    propertyFlags: UInt32; // 0
    heapIndex: UInt32;     // 4
  end;

  TVkMemoryHeap = record
    size: UInt64;          // 0
    flags: UInt32;         // 8
  end;

  TVkPhysicalDeviceMemoryProperties = record
    memoryTypeCount: UInt32;                    // 0
    memoryTypes: array[0..31] of TVkMemoryType; // 4..259
    memoryHeapCount: UInt32;                    // 260
    memoryHeaps: array[0..15] of TVkMemoryHeap; // 264..519
  end;

  { Device queue create info: 40 bytes on Win64 }
  TVkDeviceQueueCreateInfo = record
    sType: Int32;                    // 0
    pNext: PVkVoid;                // 8
    flags: UInt32;                  // 16
    queueFamilyIndex: UInt32;        // 20
    queueCount: UInt32;              // 24
    pQueuePriorities: PSingle;      // 32
  end;

  { Device create info: full 72 bytes on Win64 / 48 bytes on Win32 }
  TVkDeviceCreateInfo = record
    sType: Int32;
    pNext: PVkVoid;
    flags: UInt32;
    queueCreateInfoCount: UInt32;
    pQueueCreateInfos: ^TVkDeviceQueueCreateInfo;
    enabledLayerCount: UInt32;
    ppEnabledLayerNames: Pointer;
    enabledExtensionCount: UInt32;
    ppEnabledExtensionNames: Pointer;
    pEnabledFeatures: Pointer;
  end;


  { Memory requirements: 24 bytes }
  TVkMemoryRequirements = record
    size: UInt64;             // 0
    alignment: UInt64;        // 8
    memoryTypeBits: UInt32;   // 16
  end;

  { Memory allocate info: 32 bytes on Win64 }
  TVkMemoryAllocateInfo = record
    sType: Int32;              // 0
    pNext: PVkVoid;           // 8
    allocationSize: UInt64;    // 16
    memoryTypeIndex: UInt32;   // 24
  end;

  { Buffer create info: 56 bytes on Win64 (we write the first 40) }
  TVkBufferCreateInfo = record
    sType: Int32;
    pNext: PVkVoid;
    flags: UInt32;
    size: UInt64;
    usage: UInt32;
    sharingMode: UInt32;
    queueFamilyIndexCount: UInt32;
    pQueueFamilyIndices: PUInt32;
  end;


  { Command pool create info: 24 bytes }
  TVkCommandPoolCreateInfo = record
    sType: Int32;        // 0
    pNext: PVkVoid;     // 8
    flags: UInt32;       // 16
    queueFamilyIndex: UInt32; // 20
  end;

  { Command buffer allocate info: 32 bytes }
  TVkCommandBufferAllocateInfo = record
    sType: Int32;              // 0
    pNext: PVkVoid;            // 8
    commandPool: VkCommandPool; // 16
    level: UInt32;              // 24
    commandBufferCount: UInt32; // 28
  end;

  { Command buffer begin info: 32 bytes }
  TVkCommandBufferBeginInfo = record
    sType: Int32;
    pNext: PVkVoid;
    flags: UInt32;
    pInheritanceInfo: Pointer;
  end;

  { Submit info: full 72 bytes on Win64 / 44 bytes on Win32 }
  TVkSubmitInfo = record
    sType: Int32;
    pNext: PVkVoid;
    waitSemaphoreCount: UInt32;
    pWaitSemaphores: Pointer;
    pWaitDstStageMask: Pointer;
    commandBufferCount: UInt32;
    pCommandBuffers: Pointer;
    signalSemaphoreCount: UInt32;
    pSignalSemaphores: Pointer;
  end;


  { Descriptor set layout binding: 24 bytes on Win64 }
  TVkDescriptorSetLayoutBinding = record
    binding: UInt32;           // 0
    descriptorType: UInt32;    // 4
    descriptorCount: UInt32;   // 8
    stageFlags: UInt32;        // 12
    pImmutableSamplers: Pointer; // 16
  end;

  { Descriptor set layout create info: 32 bytes }
  TVkDescriptorSetLayoutCreateInfo = record
    sType: Int32;          // 0
    pNext: PVkVoid;       // 8
    flags: UInt32;         // 16
    bindingCount: UInt32;   // 20
    pBindings: Pointer;    // 24
  end;

  { Descriptor pool size: 8 bytes }
  TVkDescriptorPoolSize = record
    descriptorType: UInt32;   // 0
    descriptorCount: UInt32;  // 4
  end;

  { Descriptor pool create info: 40 bytes on Win64 (we write the first 32) }
  TVkDescriptorPoolCreateInfo = record
    sType: Int32;           // 0
    pNext: PVkVoid;        // 8
    flags: UInt32;          // 16
    maxSets: UInt32;        // 20
    poolSizeCount: UInt32;  // 24
    pPoolSizes: Pointer;    // 32
  end;

  { Descriptor set allocate info: 40 bytes on Win64 (we write the first 32) }
  TVkDescriptorSetAllocateInfo = record
    sType: Int32;              // 0
    pNext: PVkVoid;            // 8
    descriptorPool: VkDescriptorPool; // 16
    descriptorSetCount: UInt32; // 24
    pSetLayouts: Pointer;       // 32
  end;

  { Descriptor buffer info: 24 bytes }
  TVkDescriptorBufferInfo = record
    buffer: VkBuffer;  // 0
    offset: UInt64;    // 8
    range: UInt64;     // 16
  end;

  { Write descriptor set: 64 bytes on Win64 (we write the first 56) }
  TVkWriteDescriptorSet = record
    sType: Int32;
    pNext: PVkVoid;
    dstSet: VkDescriptorSet;
    dstBinding: UInt32;
    dstArrayElement: UInt32;
    descriptorCount: UInt32;
    descriptorType: UInt32;
    pImageInfo: Pointer;
    pBufferInfo: Pointer;
    pTexelBufferView: Pointer;
  end;


  { Push constant range: 12 bytes }
  TVkPushConstantRange = record
    stageFlags: UInt32; // 0
    offset: UInt32;     // 4
    size: UInt32;       // 8
  end;

  { Pipeline layout create info: 48 bytes on Win64 (we write the first 40) }
  TVkPipelineLayoutCreateInfo = record
    sType: Int32;                    // 0
    pNext: PVkVoid;                  // 8
    flags: UInt32;                   // 16
    setLayoutCount: UInt32;          // 20
    pSetLayouts: Pointer;            // 24
    pushConstantRangeCount: UInt32;  // 32
    pPushConstantRanges: Pointer;    // 40
  end;

  { Shader module create info: 40 bytes }
  TVkShaderModuleCreateInfo = record
    sType: Int32;        // 0
    pNext: PVkVoid;      // 8
    flags: UInt32;       // 16
    codeSize: UInt64;     // 24
    pCode: Pointer;      // 32
  end;

  { Pipeline shader stage create info: 48 bytes on Win64 (we write the first 40) }
  TVkPipelineShaderStageCreateInfo = record
    sType: Int32;
    pNext: PVkVoid;
    flags: UInt32;
    stage: UInt32;
    module: VkShaderModule;
    pName: PAnsiChar;
    pSpecializationInfo: Pointer;
  end;

  { Compute pipeline create info: 96 bytes on Win64 (we write the first 80) }
  TVkComputePipelineCreateInfo = record
    sType: Int32;
    pNext: PVkVoid;
    flags: UInt32;
    stage: TVkPipelineShaderStageCreateInfo;
    layout: VkPipelineLayout;
    basePipelineHandle: VkPipeline;
    basePipelineIndex: Int32;
  end;

{ Optional shaderc_shared.dll fallback (runtime GLSL -> SPIR-V compile) }
  Tshaderc_compiler_initialize = function: THandle; cdecl;

  Tshaderc_compiler_release = procedure(compiler: THandle); cdecl;

  Tshaderc_compile_options_initialize = function: THandle; cdecl;

  Tshaderc_compile_options_release = procedure(options: THandle); cdecl;

  Tshaderc_compile_options_set_target_env = procedure(options: THandle; target: UInt32; version: UInt32); cdecl;

  Tshaderc_compile_into_spv = function(compiler: THandle; source_text: PAnsiChar; source_text_size: NativeUInt; shader_kind: UInt32; input_file_name: PAnsiChar; entry_point_name: PAnsiChar; additional_options: THandle): THandle; cdecl;

  Tshaderc_result_get_compilation_status = function(result: THandle): UInt32; cdecl;

  Tshaderc_result_get_bytes = function(result: THandle): PAnsiChar; cdecl;

  Tshaderc_result_get_length = function(result: THandle): NativeUInt; cdecl;

  Tshaderc_result_get_error_message = function(result: THandle): PAnsiChar; cdecl;

  Tshaderc_result_release = procedure(result: THandle); cdecl;

const
  SHADERC_COMPUTE_SHADER = 2;                 // shaderc_compute_shader enum value
  SHADERC_TARGET_ENV_VULKAN = 0;              // shaderc_target_env_vulkan
  SHADERC_ENV_VERSION_VULKAN_1_1 = $00401000;  // VK_API_VERSION_1_1
  SHADERC_STATUS_SUCCESS = 0;                 // shaderc_compilation_status_success

{ ===================== GLSL 450 compute shader source ====================== }

const
  COMPUTE_SHADER_SRC: string = '#version 450'#10 + 'layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;'#10 + #10 + 'struct DataRow {'#10 + '    int recNo;'#10 + '    int category;'#10 + '    float amount;'#10 + '    int reserved;'#10 + '    uvec4 textPack;'#10 + '};'#10 + #10 + 'layout(std430, set = 0, binding = 0) readonly buffer InputBuffer { DataRow rows[]; };'#10 + 'layout(std430, set = 0, binding = 1) writeonly buffer OutputBuffer { int hitRecNos[]; };'#10 +
    'layout(std430, set = 0, binding = 2) coherent buffer CounterBuffer { uint matchCount; uint maxOut; };'#10 + #10 + 'layout(push_constant) uniform PushConstants {'#10 + '    int uRowCount;'#10 + '    int uTargetCategory;'#10 + '    float uMinAmount;'#10 + '    int uSearchLen;'#10 + '    uvec4 uSearchPack;'#10 + '} pc;'#10 + #10 + 'uint getChar(uvec4 pack, int idx) {'#10 + '    uint word = pack[idx >> 2];'#10 + '    uint shift = uint((idx & 3) * 8);'#10 + '    return (word >> shift) & 0xFFu;'#10 + '}'#10
    + #10 + 'bool matchText(uvec4 rowPack) {'#10 + '    if (pc.uSearchLen <= 0) return true;'#10 + '    if (pc.uSearchLen > 16) return false;'#10 + '    int maxStart = 16 - pc.uSearchLen;'#10 + '    for (int start = 0; start <= maxStart; ++start) {'#10 + '        bool ok = true;'#10 + '        for (int j = 0; j < pc.uSearchLen; ++j) {'#10 + '            uint rc = getChar(rowPack, start + j);'#10 + '            if (rc == 0u || rc != getChar(pc.uSearchPack, j)) {'#10 + '                ok = false;'#10 +
    '                break;'#10 + '            }'#10 + '        }'#10 + '        if (ok) return true;'#10 + '    }'#10 + '    return false;'#10 + '}'#10 + #10 + 'void main() {'#10 + '    uint idx = gl_GlobalInvocationID.x;'#10 + '    if (idx >= uint(pc.uRowCount)) return;'#10 + #10 + '    DataRow r = rows[idx];'#10 + '    if (pc.uTargetCategory > 0 && r.category != pc.uTargetCategory) return;'#10 + '    if (r.amount < pc.uMinAmount) return;'#10 + '    if (!matchText(r.textPack)) return;'#10 + #10 +
    '    uint slot = atomicAdd(matchCount, 1u);'#10 + '    if (slot < maxOut) { hitRecNos[slot] = r.recNo; }'#10 + '}';

{ Pre-compiled SPIR-V binary of COMPUTE_SHADER_SRC (GLSL 450 -> SPIR-V 1.3,
  target environment Vulkan 1.1). Produced offline with glslangValidator and
  validated with spirv-val --target-env vulkan1.1: entry point "main",
  1 thread per row (local_size 256), std430 storage buffers set=0 binding
  0..2, 32-byte push constants at offsets 0/4/8/12/16, ArrayStride 32.
  Used directly at runtime so NO external tools or files are required. }
  { Pre-compiled SPIR-V binary of COMPUTE_SHADER_SRC below (GLSL 450 -> SPIR-V 1.3,
    targeting Vulkan 1.1). Compiled with glslangValidator 15.2.0; validated with
    spirv-val --target-env vulkan1.1. Entry point "main", 1 compute invocation
    per row: bindings set=0 binding=0..2 (std430), 32-byte push constants at
    offsets 0/4/8/12/16, ArrayStride 32. Zero external tools needed at runtime. }
  SPIRV_BINARY: array[0..1447] of UInt32 = ($07230203, $00010300, $0008000B, $000000DD, $00000000, $00020011, $00000001, $0006000B, $00000001, $4C534C47, $6474732E, $3035342E, $00000000, $0003000E, $00000000, $00000001, $0006000F, $00000005, $00000004, $6E69616D, $00000000, $00000082, $00060010, $00000004, $00000011, $00000100, $00000001, $00000001, $00030003, $00000002, $000001C2, $00040005, $00000004, $6E69616D, $00000000, $00060005, $0000000E, $43746567, $28726168, $3B347576, $003B3169, $00040005,
    $0000000C, $6B636170, $00000000, $00030005, $0000000D, $00786469, $00060005, $00000013, $6374616D, $78655468, $75762874, $00003B34, $00040005, $00000012, $50776F72, $006B6361, $00040005, $00000016, $64726F77, $00000000, $00040005, $0000001C, $66696873, $00000074, $00060005, $0000002B, $68737550, $736E6F43, $746E6174, $00000073, $00060006, $0000002B, $00000000, $776F5275, $6E756F43, $00000074, $00070006, $0000002B, $00000001, $72615475, $43746567, $67657461, $0079726F, $00060006, $0000002B, $00000002,
    $6E694D75, $756F6D41, $0000746E, $00060006, $0000002B, $00000003, $61655375, $4C686372, $00006E65, $00060006, $0000002B, $00000004, $61655375, $50686372, $006B6361, $00030005, $0000002D, $00006370, $00050005, $0000003F, $5378616D, $74726174, $00000000, $00040005, $00000043, $72617473, $00000074, $00030005, $0000004D, $00006B6F, $00030005, $0000004E, $0000006A, $00030005, $00000058, $00006372, $00040005, $0000005C, $61726170, $0000006D, $00040005, $0000005E, $61726170, $0000006D, $00040005, $00000068,
    $61726170, $0000006D, $00040005, $0000006C, $61726170, $0000006D, $00030005, $0000007F, $00786469, $00080005, $00000082, $475F6C67, $61626F6C, $766E496C, $7461636F, $496E6F69, $00000044, $00040005, $0000008E, $61746144, $00776F52, $00050006, $0000008E, $00000000, $4E636572, $0000006F, $00060006, $0000008E, $00000001, $65746163, $79726F67, $00000000, $00050006, $0000008E, $00000002, $756F6D61, $0000746E, $00060006, $0000008E, $00000003, $65736572, $64657672, $00000000, $00060006, $0000008E, $00000004,
    $74786574, $6B636150, $00000000, $00030005, $00000090, $00000072, $00040005, $00000091, $61746144, $00776F52, $00050006, $00000091, $00000000, $4E636572, $0000006F, $00060006, $00000091, $00000001, $65746163, $79726F67, $00000000, $00050006, $00000091, $00000002, $756F6D61, $0000746E, $00060006, $00000091, $00000003, $65736572, $64657672, $00000000, $00060006, $00000091, $00000004, $74786574, $6B636150, $00000000, $00050005, $00000093, $75706E49, $66754274, $00726566, $00050006, $00000093, $00000000,
    $73776F72, $00000000, $00030005, $00000095, $00000000, $00040005, $000000BC, $61726170, $0000006D, $00040005, $000000C4, $746F6C73, $00000000, $00060005, $000000C5, $6E756F43, $42726574, $65666675, $00000072, $00060006, $000000C5, $00000000, $6374616D, $756F4368, $0000746E, $00050006, $000000C5, $00000001, $4F78616D, $00007475, $00030005, $000000C7, $00000000, $00060005, $000000D3, $7074754F, $75427475, $72656666, $00000000, $00060006, $000000D3, $00000000, $52746968, $6F4E6365, $00000073, $00030005,
    $000000D5, $00000000, $00030047, $0000002B, $00000002, $00050048, $0000002B, $00000000, $00000023, $00000000, $00050048, $0000002B, $00000001, $00000023, $00000004, $00050048, $0000002B, $00000002, $00000023, $00000008, $00050048, $0000002B, $00000003, $00000023, $0000000C, $00050048, $0000002B, $00000004, $00000023, $00000010, $00040047, $00000082, $0000000B, $0000001C, $00050048, $00000091, $00000000, $00000023, $00000000, $00050048, $00000091, $00000001, $00000023, $00000004, $00050048, $00000091,
    $00000002, $00000023, $00000008, $00050048, $00000091, $00000003, $00000023, $0000000C, $00050048, $00000091, $00000004, $00000023, $00000010, $00040047, $00000092, $00000006, $00000020, $00030047, $00000093, $00000002, $00040048, $00000093, $00000000, $00000018, $00050048, $00000093, $00000000, $00000023, $00000000, $00030047, $00000095, $00000018, $00040047, $00000095, $00000021, $00000000, $00040047, $00000095, $00000022, $00000000, $00030047, $000000C5, $00000002, $00040048, $000000C5, $00000000,
    $00000017, $00050048, $000000C5, $00000000, $00000023, $00000000, $00040048, $000000C5, $00000001, $00000017, $00050048, $000000C5, $00000001, $00000023, $00000004, $00030047, $000000C7, $00000017, $00040047, $000000C7, $00000021, $00000002, $00040047, $000000C7, $00000022, $00000000, $00040047, $000000D2, $00000006, $00000004, $00030047, $000000D3, $00000002, $00040048, $000000D3, $00000000, $00000019, $00050048, $000000D3, $00000000, $00000023, $00000000, $00030047, $000000D5, $00000019, $00040047,
    $000000D5, $00000021, $00000001, $00040047, $000000D5, $00000022, $00000000, $00040047, $000000DC, $0000000B, $00000019, $00020013, $00000002, $00030021, $00000003, $00000002, $00040015, $00000006, $00000020, $00000000, $00040017, $00000007, $00000006, $00000004, $00040020, $00000008, $00000007, $00000007, $00040015, $00000009, $00000020, $00000001, $00040020, $0000000A, $00000007, $00000009, $00050021, $0000000B, $00000006, $00000008, $0000000A, $00020014, $00000010, $00040021, $00000011, $00000010,
    $00000008, $00040020, $00000015, $00000007, $00000006, $0004002B, $00000009, $00000018, $00000002, $0004002B, $00000009, $0000001E, $00000003, $0004002B, $00000009, $00000020, $00000008, $0004002B, $00000006, $00000026, $000000FF, $00030016, $0000002A, $00000020, $0007001E, $0000002B, $00000009, $00000009, $0000002A, $00000009, $00000007, $00040020, $0000002C, $00000009, $0000002B, $0004003B, $0000002C, $0000002D, $00000009, $00040020, $0000002E, $00000009, $00000009, $0004002B, $00000009, $00000031,
    $00000000, $00030029, $00000010, $00000035, $0004002B, $00000009, $00000039, $00000010, $0003002A, $00000010, $0000003D, $00040020, $0000004C, $00000007, $00000010, $0004002B, $00000006, $00000061, $00000000, $0004002B, $00000009, $00000067, $00000004, $00040020, $00000069, $00000009, $00000007, $0004002B, $00000009, $00000075, $00000001, $00040017, $00000080, $00000006, $00000003, $00040020, $00000081, $00000001, $00000080, $0004003B, $00000081, $00000082, $00000001, $00040020, $00000083, $00000001,
    $00000006, $0007001E, $0000008E, $00000009, $00000009, $0000002A, $00000009, $00000007, $00040020, $0000008F, $00000007, $0000008E, $0007001E, $00000091, $00000009, $00000009, $0000002A, $00000009, $00000007, $0003001D, $00000092, $00000091, $0003001E, $00000093, $00000092, $00040020, $00000094, $0000000C, $00000093, $0004003B, $00000094, $00000095, $0000000C, $00040020, $00000097, $0000000C, $00000091, $00040020, $0000009F, $00000007, $0000002A, $00040020, $000000B5, $00000009, $0000002A, $0004001E,
    $000000C5, $00000006, $00000006, $00040020, $000000C6, $0000000C, $000000C5, $0004003B, $000000C6, $000000C7, $0000000C, $00040020, $000000C8, $0000000C, $00000006, $0004002B, $00000006, $000000CA, $00000001, $0003001D, $000000D2, $00000009, $0003001E, $000000D3, $000000D2, $00040020, $000000D4, $0000000C, $000000D3, $0004003B, $000000D4, $000000D5, $0000000C, $00040020, $000000D9, $0000000C, $00000009, $0004002B, $00000006, $000000DB, $00000100, $0006002C, $00000080, $000000DC, $000000DB, $000000CA,
    $000000CA, $00050036, $00000002, $00000004, $00000000, $00000003, $000200F8, $00000005, $0004003B, $00000015, $0000007F, $00000007, $0004003B, $0000008F, $00000090, $00000007, $0004003B, $00000008, $000000BC, $00000007, $0004003B, $00000015, $000000C4, $00000007, $00050041, $00000083, $00000084, $00000082, $00000061, $0004003D, $00000006, $00000085, $00000084, $0003003E, $0000007F, $00000085, $0004003D, $00000006, $00000086, $0000007F, $00050041, $0000002E, $00000087, $0000002D, $00000031, $0004003D,
    $00000009, $00000088, $00000087, $0004007C, $00000006, $00000089, $00000088, $000500AE, $00000010, $0000008A, $00000086, $00000089, $000300F7, $0000008C, $00000000, $000400FA, $0000008A, $0000008B, $0000008C, $000200F8, $0000008B, $000100FD, $000200F8, $0000008C, $0004003D, $00000006, $00000096, $0000007F, $00060041, $00000097, $00000098, $00000095, $00000031, $00000096, $0004003D, $00000091, $00000099, $00000098, $00050051, $00000009, $0000009A, $00000099, $00000000, $00050041, $0000000A, $0000009B,
    $00000090, $00000031, $0003003E, $0000009B, $0000009A, $00050051, $00000009, $0000009C, $00000099, $00000001, $00050041, $0000000A, $0000009D, $00000090, $00000075, $0003003E, $0000009D, $0000009C, $00050051, $0000002A, $0000009E, $00000099, $00000002, $00050041, $0000009F, $000000A0, $00000090, $00000018, $0003003E, $000000A0, $0000009E, $00050051, $00000009, $000000A1, $00000099, $00000003, $00050041, $0000000A, $000000A2, $00000090, $0000001E, $0003003E, $000000A2, $000000A1, $00050051, $00000007,
    $000000A3, $00000099, $00000004, $00050041, $00000008, $000000A4, $00000090, $00000067, $0003003E, $000000A4, $000000A3, $00050041, $0000002E, $000000A5, $0000002D, $00000075, $0004003D, $00000009, $000000A6, $000000A5, $000500AD, $00000010, $000000A7, $000000A6, $00000031, $000300F7, $000000A9, $00000000, $000400FA, $000000A7, $000000A8, $000000A9, $000200F8, $000000A8, $00050041, $0000000A, $000000AA, $00000090, $00000075, $0004003D, $00000009, $000000AB, $000000AA, $00050041, $0000002E, $000000AC,
    $0000002D, $00000075, $0004003D, $00000009, $000000AD, $000000AC, $000500AB, $00000010, $000000AE, $000000AB, $000000AD, $000200F9, $000000A9, $000200F8, $000000A9, $000700F5, $00000010, $000000AF, $000000A7, $0000008C, $000000AE, $000000A8, $000300F7, $000000B1, $00000000, $000400FA, $000000AF, $000000B0, $000000B1, $000200F8, $000000B0, $000100FD, $000200F8, $000000B1, $00050041, $0000009F, $000000B3, $00000090, $00000018, $0004003D, $0000002A, $000000B4, $000000B3, $00050041, $000000B5, $000000B6,
    $0000002D, $00000018, $0004003D, $0000002A, $000000B7, $000000B6, $000500B8, $00000010, $000000B8, $000000B4, $000000B7, $000300F7, $000000BA, $00000000, $000400FA, $000000B8, $000000B9, $000000BA, $000200F8, $000000B9, $000100FD, $000200F8, $000000BA, $00050041, $00000008, $000000BD, $00000090, $00000067, $0004003D, $00000007, $000000BE, $000000BD, $0003003E, $000000BC, $000000BE, $00050039, $00000010, $000000BF, $00000013, $000000BC, $000400A8, $00000010, $000000C0, $000000BF, $000300F7, $000000C2,
    $00000000, $000400FA, $000000C0, $000000C1, $000000C2, $000200F8, $000000C1, $000100FD, $000200F8, $000000C2, $00050041, $000000C8, $000000C9, $000000C7, $00000031, $000700EA, $00000006, $000000CB, $000000C9, $000000CA, $00000061, $000000CA, $0003003E, $000000C4, $000000CB, $0004003D, $00000006, $000000CC, $000000C4, $00050041, $000000C8, $000000CD, $000000C7, $00000075, $0004003D, $00000006, $000000CE, $000000CD, $000500B0, $00000010, $000000CF, $000000CC, $000000CE, $000300F7, $000000D1, $00000000,
    $000400FA, $000000CF, $000000D0, $000000D1, $000200F8, $000000D0, $0004003D, $00000006, $000000D6, $000000C4, $00050041, $0000000A, $000000D7, $00000090, $00000031, $0004003D, $00000009, $000000D8, $000000D7, $00060041, $000000D9, $000000DA, $000000D5, $00000031, $000000D6, $0003003E, $000000DA, $000000D8, $000200F9, $000000D1, $000200F8, $000000D1, $000100FD, $00010038, $00050036, $00000006, $0000000E, $00000000, $0000000B, $00030037, $00000008, $0000000C, $00030037, $0000000A, $0000000D, $000200F8,
    $0000000F, $0004003B, $00000015, $00000016, $00000007, $0004003B, $00000015, $0000001C, $00000007, $0004003D, $00000009, $00000017, $0000000D, $000500C3, $00000009, $00000019, $00000017, $00000018, $00050041, $00000015, $0000001A, $0000000C, $00000019, $0004003D, $00000006, $0000001B, $0000001A, $0003003E, $00000016, $0000001B, $0004003D, $00000009, $0000001D, $0000000D, $000500C7, $00000009, $0000001F, $0000001D, $0000001E, $00050084, $00000009, $00000021, $0000001F, $00000020, $0004007C, $00000006,
    $00000022, $00000021, $0003003E, $0000001C, $00000022, $0004003D, $00000006, $00000023, $00000016, $0004003D, $00000006, $00000024, $0000001C, $000500C2, $00000006, $00000025, $00000023, $00000024, $000500C7, $00000006, $00000027, $00000025, $00000026, $000200FE, $00000027, $00010038, $00050036, $00000010, $00000013, $00000000, $00000011, $00030037, $00000008, $00000012, $000200F8, $00000014, $0004003B, $0000000A, $0000003F, $00000007, $0004003B, $0000000A, $00000043, $00000007, $0004003B, $0000004C,
    $0000004D, $00000007, $0004003B, $0000000A, $0000004E, $00000007, $0004003B, $00000015, $00000058, $00000007, $0004003B, $00000008, $0000005C, $00000007, $0004003B, $0000000A, $0000005E, $00000007, $0004003B, $00000008, $00000068, $00000007, $0004003B, $0000000A, $0000006C, $00000007, $00050041, $0000002E, $0000002F, $0000002D, $0000001E, $0004003D, $00000009, $00000030, $0000002F, $000500B3, $00000010, $00000032, $00000030, $00000031, $000300F7, $00000034, $00000000, $000400FA, $00000032, $00000033,
    $00000034, $000200F8, $00000033, $000200FE, $00000035, $000200F8, $00000034, $00050041, $0000002E, $00000037, $0000002D, $0000001E, $0004003D, $00000009, $00000038, $00000037, $000500AD, $00000010, $0000003A, $00000038, $00000039, $000300F7, $0000003C, $00000000, $000400FA, $0000003A, $0000003B, $0000003C, $000200F8, $0000003B, $000200FE, $0000003D, $000200F8, $0000003C, $00050041, $0000002E, $00000040, $0000002D, $0000001E, $0004003D, $00000009, $00000041, $00000040, $00050082, $00000009, $00000042,
    $00000039, $00000041, $0003003E, $0000003F, $00000042, $0003003E, $00000043, $00000031, $000200F9, $00000044, $000200F8, $00000044, $000400F6, $00000046, $00000047, $00000000, $000200F9, $00000048, $000200F8, $00000048, $0004003D, $00000009, $00000049, $00000043, $0004003D, $00000009, $0000004A, $0000003F, $000500B3, $00000010, $0000004B, $00000049, $0000004A, $000400FA, $0000004B, $00000045, $00000046, $000200F8, $00000045, $0003003E, $0000004D, $00000035, $0003003E, $0000004E, $00000031, $000200F9,
    $0000004F, $000200F8, $0000004F, $000400F6, $00000051, $00000052, $00000000, $000200F9, $00000053, $000200F8, $00000053, $0004003D, $00000009, $00000054, $0000004E, $00050041, $0000002E, $00000055, $0000002D, $0000001E, $0004003D, $00000009, $00000056, $00000055, $000500B1, $00000010, $00000057, $00000054, $00000056, $000400FA, $00000057, $00000050, $00000051, $000200F8, $00000050, $0004003D, $00000009, $00000059, $00000043, $0004003D, $00000009, $0000005A, $0000004E, $00050080, $00000009, $0000005B,
    $00000059, $0000005A, $0004003D, $00000007, $0000005D, $00000012, $0003003E, $0000005C, $0000005D, $0003003E, $0000005E, $0000005B, $00060039, $00000006, $0000005F, $0000000E, $0000005C, $0000005E, $0003003E, $00000058, $0000005F, $0004003D, $00000006, $00000060, $00000058, $000500AA, $00000010, $00000062, $00000060, $00000061, $000400A8, $00000010, $00000063, $00000062, $000300F7, $00000065, $00000000, $000400FA, $00000063, $00000064, $00000065, $000200F8, $00000064, $0004003D, $00000006, $00000066,
    $00000058, $00050041, $00000069, $0000006A, $0000002D, $00000067, $0004003D, $00000007, $0000006B, $0000006A, $0003003E, $00000068, $0000006B, $0004003D, $00000009, $0000006D, $0000004E, $0003003E, $0000006C, $0000006D, $00060039, $00000006, $0000006E, $0000000E, $00000068, $0000006C, $000500AB, $00000010, $0000006F, $00000066, $0000006E, $000200F9, $00000065, $000200F8, $00000065, $000700F5, $00000010, $00000070, $00000062, $00000050, $0000006F, $00000064, $000300F7, $00000072, $00000000, $000400FA,
    $00000070, $00000071, $00000072, $000200F8, $00000071, $0003003E, $0000004D, $0000003D, $000200F9, $00000051, $000200F8, $00000072, $000200F9, $00000052, $000200F8, $00000052, $0004003D, $00000009, $00000074, $0000004E, $00050080, $00000009, $00000076, $00000074, $00000075, $0003003E, $0000004E, $00000076, $000200F9, $0000004F, $000200F8, $00000051, $0004003D, $00000010, $00000077, $0000004D, $000300F7, $00000079, $00000000, $000400FA, $00000077, $00000078, $00000079, $000200F8, $00000078, $000200FE,
    $00000035, $000200F8, $00000079, $000200F9, $00000047, $000200F8, $00000047, $0004003D, $00000009, $0000007B, $00000043, $00050080, $00000009, $0000007C, $0000007B, $00000075, $0003003E, $00000043, $0000007C, $000200F9, $00000044, $000200F8, $00000046, $000200FE, $0000003D, $00010038);

type
  { Push constant block mirrored on the CPU side - MUST match the shader's
    std430 layout exactly: 32 bytes (offsets 0/4/8/12/16). }
  TVulkanPushConstants = packed record
    RowCount: Int32;            // 0
    TargetCategory: Int32;      // 4
    MinAmount: Single;          // 8
    SearchLen: Int32;           // 12
    SearchPack: array[0..3] of UInt32; // 16..31
  end;

var
  GVkLib: THandle = 0;                              // loader DLL, shared
  GvkGetInstanceProcAddr: TvkGetInstanceProcAddrFunc = nil; // loader entry, shared

{ Per-object resolved entry points: device-level pointers from
  vkGetDeviceProcAddr are only valid for the device they were queried from,
  so each filter instance keeps its own table. }
{ FProcs lives in the class; declared here in the implementation because the
  record type is implementation-only. }

{ Fetch a global-level entry point. vkCreateInstance and vkEnumerateInstanceVersion
  are the only queries officially allowed with a NULL instance. }

function VkGlobalProc(const AName: AnsiString): Pointer;
begin
  Result := GvkGetInstanceProcAddr(0, PAnsiChar(AName));
end;

{ Fetch an instance-level entry point (physical-device functions, vkGetDeviceProcAddr). }
function VkInstanceProc(AInstance: VkInstance; const AName: AnsiString): Pointer;
begin
  Result := GvkGetInstanceProcAddr(AInstance, PAnsiChar(AName));
end;

procedure VkCheck(AResult: VkResult; const AContext: string);
begin
  if AResult <> VK_SUCCESS then
    raise Exception.CreateFmt('Vulkan error %d in %s.', [AResult, AContext]);
end;

{ TVulkanPushConstants layout assertion (fail at compile time if the packed
  record ever changes). }
{$IF SizeOf(TVulkanPushConstants) <> 32}
  {$MESSAGE ERROR 'TVulkanPushConstants must be exactly 32 bytes'}
{$IFEND}
{$IF SizeOf(TGPUDataRow) <> 32}
  {$MESSAGE ERROR 'TGPUDataRow must be exactly 32 bytes (std430)'}
{$IFEND}

{ Local helper: pick a memory type satisfying all requested property bits.
  Declared here (before first use in CreateBuffers / Attach) and implemented at
  the bottom of the unit. }
function FindMemoryType(AtypeBits: UInt32; const AMemProps: TVkPhysicalDeviceMemoryProperties; AProps: UInt32): UInt32; forward;

{ TDataSetVulkanFilter }

{ Fetch a device-level entry point through this instance's resolved
  vkGetDeviceProcAddr; a method so it can read FProcs directly. }
function TDataSetVulkanFilter.VkDeviceProc(ADevice: VkDevice; const AName: AnsiString): Pointer;
begin
  Result := FProcs.vkGetDeviceProcAddr(ADevice, PAnsiChar(AName));
end;

constructor TDataSetVulkanFilter.Create(AMaxResults: Integer);
begin
  inherited Create;
  FMaxResults := AMaxResults;
  if FMaxResults < 1 then
    FMaxResults := 1;
  LoadVulkanLibrary;
  InitVulkan;
  CreatePipelineObjects;
  CreateBuffers;
  FInitialized := True;
end;

destructor TDataSetVulkanFilter.Destroy;
begin
  CleanupVulkan;
  inherited;
end;

procedure TDataSetVulkanFilter.LoadVulkanLibrary;
begin
  if GVkLib = 0 then
  begin
    GVkLib := LoadLibrary(VULKAN_DLL);
    if GVkLib = 0 then
      raise Exception.Create('Failed to load ' + VULKAN_DLL + '. Is a Vulkan 1.1+ runtime (driver / LunarG loader) installed?');
    @GvkGetInstanceProcAddr := GetProcAddress(GVkLib, 'vkGetInstanceProcAddr');
    if not Assigned(GvkGetInstanceProcAddr) then
      raise Exception.Create('vkGetInstanceProcAddr not found in ' + VULKAN_DLL + '.');
  end;
  FVulkanLoaded := True;
end;

procedure TDataSetVulkanFilter.InitVulkan;
var
  AppInfo: TVkApplicationInfo;
  InstanceCI: TVkInstanceCreateInfo;
  DeviceCount, I, J: UInt32;
  Devices: array of VkPhysicalDevice;
  FamilyCount: UInt32;
  Families: array of TVkQueueFamilyProperties;
  PhysProps: TVkPhysicalDeviceProperties;
  QueueCI: TVkDeviceQueueCreateInfo;
  DeviceCI: TVkDeviceCreateInfo;
  QueuePriority: Single;
  CommandPoolCI: TVkCommandPoolCreateInfo;
  CommandBufferAI: TVkCommandBufferAllocateInfo;
begin
  FillChar(AppInfo, SizeOf(AppInfo), 0);
  AppInfo.sType := VK_STRUCTURE_TYPE_APPLICATION_INFO;
  AppInfo.pApplicationName := 'uDataSetVulkanFilter';
  AppInfo.applicationVersion := $00010000; // VK_MAKE_VERSION(1,0,0)
  AppInfo.pEngineName := 'Yutani Engine';
  AppInfo.engineVersion := $00010000;
  AppInfo.apiVersion := VK_API_VERSION_1_1;

  // Headless: no layers, no surface/swapchain extensions.
  FillChar(InstanceCI, SizeOf(InstanceCI), 0);
  InstanceCI.sType := VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
  InstanceCI.pApplicationInfo := @AppInfo;

  @FProcs.vkCreateInstance := VkGlobalProc('vkCreateInstance');
  if not Assigned(FProcs.vkCreateInstance) then
    raise Exception.Create('vkCreateInstance not available (Vulkan loader too old?).');
  VkCheck(FProcs.vkCreateInstance(@InstanceCI, nil, @FInstance), 'vkCreateInstance');

  { Instance-level entry points. NOTE: vkGetDeviceProcAddr itself must be
    queried WITH the instance handle - querying it with NULL returns nil on
    real loaders, even though the spec text lists it among the global
    functions. }
  @FProcs.vkEnumeratePhysicalDevices := VkInstanceProc(FInstance, 'vkEnumeratePhysicalDevices');
  @FProcs.vkGetPhysicalDeviceProperties := VkInstanceProc(FInstance, 'vkGetPhysicalDeviceProperties');
  @FProcs.vkGetPhysicalDeviceQueueFamilyProperties := VkInstanceProc(FInstance, 'vkGetPhysicalDeviceQueueFamilyProperties');
  @FProcs.vkGetPhysicalDeviceMemoryProperties := VkInstanceProc(FInstance, 'vkGetPhysicalDeviceMemoryProperties');
  @FProcs.vkCreateDevice := VkInstanceProc(FInstance, 'vkCreateDevice');
  @FProcs.vkGetDeviceProcAddr := VkInstanceProc(FInstance, 'vkGetDeviceProcAddr');
  @FProcs.vkDestroyInstance := VkInstanceProc(FInstance, 'vkDestroyInstance');
  if (not Assigned(FProcs.vkEnumeratePhysicalDevices)) or (not Assigned(FProcs.vkCreateDevice)) then
    raise Exception.Create('Required instance-level Vulkan entry points are missing.');

  VkCheck(FProcs.vkEnumeratePhysicalDevices(FInstance, @DeviceCount, nil), 'vkEnumeratePhysicalDevices');
  if DeviceCount = 0 then
    raise Exception.Create('No Vulkan physical devices found.');
  SetLength(Devices, DeviceCount);
  VkCheck(FProcs.vkEnumeratePhysicalDevices(FInstance, @DeviceCount, Pointer(Devices)), 'vkEnumeratePhysicalDevices');

  { Pick the first physical device that exposes a compute queue family. }
  FPhysicalDevice := 0;
  FQueueFamily := High(UInt32);
  for I := 0 to DeviceCount - 1 do
  begin
    FillChar(PhysProps, SizeOf(PhysProps), 0);
    FProcs.vkGetPhysicalDeviceProperties(Devices[I], @PhysProps);
    if PhysProps.apiVersion < VK_API_VERSION_1_1 then
      Continue; // need Vulkan 1.1+ (16-bit storage/scalar block layout)
    FamilyCount := 0;
    FProcs.vkGetPhysicalDeviceQueueFamilyProperties(Devices[I], @FamilyCount, nil);
    if FamilyCount = 0 then
      Continue;
    SetLength(Families, FamilyCount);
    FillChar(Families[0], SizeOf(TVkQueueFamilyProperties) * FamilyCount, 0);
    FProcs.vkGetPhysicalDeviceQueueFamilyProperties(Devices[I], @FamilyCount, @Families[0]);
    for J := 0 to FamilyCount - 1 do
      if (Families[J].queueFlags and VK_QUEUE_COMPUTE_BIT) <> 0 then
      begin
        FPhysicalDevice := Devices[I];
        FQueueFamily := J;
        Break;
      end;
    if FPhysicalDevice <> 0 then
      Break;
  end;
  if FPhysicalDevice = 0 then
    raise Exception.Create('No physical device with a Vulkan 1.1 compute queue was found.');

  { Logical device with one compute queue, no extensions, no features. }
  QueuePriority := 1.0;
  FillChar(QueueCI, SizeOf(QueueCI), 0);
  QueueCI.sType := VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
  QueueCI.queueFamilyIndex := FQueueFamily;
  QueueCI.queueCount := 1;
  QueueCI.pQueuePriorities := @QueuePriority;

  FillChar(DeviceCI, SizeOf(DeviceCI), 0);
  DeviceCI.sType := VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
  DeviceCI.queueCreateInfoCount := 1;
  DeviceCI.pQueueCreateInfos := @QueueCI;

  VkCheck(FProcs.vkCreateDevice(FPhysicalDevice, @DeviceCI, nil, @FDevice), 'vkCreateDevice');

  @FProcs.vkDestroyDevice := VkDeviceProc(FDevice, 'vkDestroyDevice');
  @FProcs.vkGetDeviceQueue := VkDeviceProc(FDevice, 'vkGetDeviceQueue');
  @FProcs.vkCreateBuffer := VkDeviceProc(FDevice, 'vkCreateBuffer');
  @FProcs.vkDestroyBuffer := VkDeviceProc(FDevice, 'vkDestroyBuffer');
  @FProcs.vkAllocateMemory := VkDeviceProc(FDevice, 'vkAllocateMemory');
  @FProcs.vkFreeMemory := VkDeviceProc(FDevice, 'vkFreeMemory');
  @FProcs.vkGetBufferMemoryRequirements := VkDeviceProc(FDevice, 'vkGetBufferMemoryRequirements');
  @FProcs.vkBindBufferMemory := VkDeviceProc(FDevice, 'vkBindBufferMemory');
  @FProcs.vkMapMemory := VkDeviceProc(FDevice, 'vkMapMemory');
  @FProcs.vkUnmapMemory := VkDeviceProc(FDevice, 'vkUnmapMemory');
  @FProcs.vkCreateDescriptorSetLayout := VkDeviceProc(FDevice, 'vkCreateDescriptorSetLayout');
  @FProcs.vkDestroyDescriptorSetLayout := VkDeviceProc(FDevice, 'vkDestroyDescriptorSetLayout');
  @FProcs.vkCreateDescriptorPool := VkDeviceProc(FDevice, 'vkCreateDescriptorPool');
  @FProcs.vkDestroyDescriptorPool := VkDeviceProc(FDevice, 'vkDestroyDescriptorPool');
  @FProcs.vkAllocateDescriptorSets := VkDeviceProc(FDevice, 'vkAllocateDescriptorSets');
  @FProcs.vkUpdateDescriptorSets := VkDeviceProc(FDevice, 'vkUpdateDescriptorSets');
  @FProcs.vkCreatePipelineLayout := VkDeviceProc(FDevice, 'vkCreatePipelineLayout');
  @FProcs.vkDestroyPipelineLayout := VkDeviceProc(FDevice, 'vkDestroyPipelineLayout');
  @FProcs.vkCreateShaderModule := VkDeviceProc(FDevice, 'vkCreateShaderModule');
  @FProcs.vkDestroyShaderModule := VkDeviceProc(FDevice, 'vkDestroyShaderModule');
  @FProcs.vkCreateComputePipelines := VkDeviceProc(FDevice, 'vkCreateComputePipelines');
  @FProcs.vkDestroyPipeline := VkDeviceProc(FDevice, 'vkDestroyPipeline');
  @FProcs.vkCreateCommandPool := VkDeviceProc(FDevice, 'vkCreateCommandPool');
  @FProcs.vkDestroyCommandPool := VkDeviceProc(FDevice, 'vkDestroyCommandPool');
  @FProcs.vkAllocateCommandBuffers := VkDeviceProc(FDevice, 'vkAllocateCommandBuffers');
  @FProcs.vkBeginCommandBuffer := VkDeviceProc(FDevice, 'vkBeginCommandBuffer');
  @FProcs.vkEndCommandBuffer := VkDeviceProc(FDevice, 'vkEndCommandBuffer');
  @FProcs.vkResetCommandBuffer := VkDeviceProc(FDevice, 'vkResetCommandBuffer');
  @FProcs.vkCmdBindPipeline := VkDeviceProc(FDevice, 'vkCmdBindPipeline');
  @FProcs.vkCmdBindDescriptorSets := VkDeviceProc(FDevice, 'vkCmdBindDescriptorSets');
  @FProcs.vkCmdPushConstants := VkDeviceProc(FDevice, 'vkCmdPushConstants');
  @FProcs.vkCmdDispatch := VkDeviceProc(FDevice, 'vkCmdDispatch');
  @FProcs.vkQueueSubmit := VkDeviceProc(FDevice, 'vkQueueSubmit');
  @FProcs.vkQueueWaitIdle := VkDeviceProc(FDevice, 'vkQueueWaitIdle');

  FProcs.vkGetDeviceQueue(FDevice, FQueueFamily, 0, @FQueue);

  { Command pool + one primary command buffer, re-recorded on every Filter. }
  FillChar(CommandPoolCI, SizeOf(CommandPoolCI), 0);
  CommandPoolCI.sType := VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
  CommandPoolCI.queueFamilyIndex := FQueueFamily;
  CommandPoolCI.flags := VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
  VkCheck(FProcs.vkCreateCommandPool(FDevice, @CommandPoolCI, nil, @FCommandPool), 'vkCreateCommandPool');

  FillChar(CommandBufferAI, SizeOf(CommandBufferAI), 0);
  CommandBufferAI.sType := VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
  CommandBufferAI.commandPool := FCommandPool;
  CommandBufferAI.level := VK_COMMAND_BUFFER_LEVEL_PRIMARY;
  CommandBufferAI.commandBufferCount := 1;
  VkCheck(FProcs.vkAllocateCommandBuffers(FDevice, @CommandBufferAI, @FCommandBuffer), 'vkAllocateCommandBuffers');
end;

{ Try to compile COMPUTE_SHADER_SRC at runtime through shaderc_shared.dll.
  Returns nil if the DLL or any entry point is unavailable, or on any error:
  the embedded SPIR-V binary is then used instead. }
function TDataSetVulkanFilter.CompileShaderViaShaderc: TBytes;
var
  Lib: THandle;
  compiler_init: Tshaderc_compiler_initialize;
  compiler_release: Tshaderc_compiler_release;
  options_init: Tshaderc_compile_options_initialize;
  options_release: Tshaderc_compile_options_release;
  options_set_target_env: Tshaderc_compile_options_set_target_env;
  compile_into_spv: Tshaderc_compile_into_spv;
  get_status: Tshaderc_result_get_compilation_status;
  get_bytes: Tshaderc_result_get_bytes;
  get_length: Tshaderc_result_get_length;
  get_error: Tshaderc_result_get_error_message;
  result_release: Tshaderc_result_release;
  Compiler, Options, Res: THandle;
  SrcAnsi: UTF8String;
  BytesLen: NativeUInt;
begin
  Result := nil;
  Lib := LoadLibrary(SHADERC_DLL);
  if Lib = 0 then
    Exit; // shaderc not installed: not an error, embedded SPIR-V is used
  try
    @compiler_init := GetProcAddress(Lib, 'shaderc_compiler_initialize');
    @compiler_release := GetProcAddress(Lib, 'shaderc_compiler_release');
    @options_init := GetProcAddress(Lib, 'shaderc_compile_options_initialize');
    @options_release := GetProcAddress(Lib, 'shaderc_compile_options_release');
    @options_set_target_env := GetProcAddress(Lib, 'shaderc_compile_options_set_target_env');
    @compile_into_spv := GetProcAddress(Lib, 'shaderc_compile_into_spv');
    @get_status := GetProcAddress(Lib, 'shaderc_result_get_compilation_status');
    @get_bytes := GetProcAddress(Lib, 'shaderc_result_get_bytes');
    @get_length := GetProcAddress(Lib, 'shaderc_result_get_length');
    @get_error := GetProcAddress(Lib, 'shaderc_result_get_error_message');
    @result_release := GetProcAddress(Lib, 'shaderc_result_release');
    if (not Assigned(compiler_init)) or (not Assigned(compile_into_spv)) or (not Assigned(get_status)) or (not Assigned(get_bytes)) or (not Assigned(get_length)) then
      Exit;

    Compiler := compiler_init();
    if Compiler = 0 then
      Exit;
    try
      Options := 0;
      if Assigned(options_init) then
      begin
        Options := options_init();
        if (Options <> 0) and Assigned(options_set_target_env) then
          options_set_target_env(Options, SHADERC_TARGET_ENV_VULKAN, SHADERC_ENV_VERSION_VULKAN_1_1);
      end;

      SrcAnsi := UTF8String(COMPUTE_SHADER_SRC);
      Res := compile_into_spv(Compiler, PAnsiChar(SrcAnsi), Length(SrcAnsi), SHADERC_COMPUTE_SHADER, 'main.comp', 'main', Options);
      if Res = 0 then
        Exit;
      try
        if get_status(Res) <> SHADERC_STATUS_SUCCESS then
        begin
          if Assigned(get_error) then
            raise Exception.Create('shaderc compute shader compile error: ' + string(AnsiString(get_error(Res))))
          else
            raise Exception.Create('shaderc compute shader compile error.');
          Exit;
        end;
        BytesLen := get_length(Res);
        if (BytesLen < 4) or (BytesLen mod 4 <> 0) then
          Exit;
        SetLength(Result, BytesLen);
        Move(get_bytes(Res)^, Pointer(Result)^, BytesLen);
      finally
        if Assigned(result_release) then
          result_release(Res);
      end;
    finally
      if Assigned(compiler_release) then
        compiler_release(Compiler);
      if (Options <> 0) and Assigned(options_release) then
        options_release(Options);
    end;
  finally
    FreeLibrary(Lib);
  end;
end;

procedure TDataSetVulkanFilter.CreatePipelineObjects;
var
  Bindings: array[0..2] of TVkDescriptorSetLayoutBinding;
  SetLayoutCI: TVkDescriptorSetLayoutCreateInfo;
  PushConstantRange: TVkPushConstantRange;
  PipelineLayoutCI: TVkPipelineLayoutCreateInfo;
  ShaderCode: TBytes;
  ShaderModuleCI: TVkShaderModuleCreateInfo;
  StageCI: TVkPipelineShaderStageCreateInfo;
  ComputePipelineCI: TVkComputePipelineCreateInfo;
  PoolSize: TVkDescriptorPoolSize;
  PoolCI: TVkDescriptorPoolCreateInfo;
  SetAI: TVkDescriptorSetAllocateInfo;
  B: Integer;
begin
  { Shader selection: try the optional runtime shaderc compile first; if the
    DLL is missing or anything fails, fall back to the embedded pre-compiled
    SPIR-V binary (the normal zero-dependency path). }
  ShaderCode := nil;
  try
    ShaderCode := CompileShaderViaShaderc;
  except
    ShaderCode := nil; // shaderc present but failed: use embedded binary
  end;
  if (Length(ShaderCode) < 4) or (PLongWord(Pointer(ShaderCode))^ <> $07230203) then
  begin
    // Embedded pre-compiled SPIR-V: plain SetLength + Move copy
    SetLength(ShaderCode, SizeOf(SPIRV_BINARY));
    Move(SPIRV_BINARY[0], ShaderCode[0], SizeOf(SPIRV_BINARY));
  end;

  { Descriptor set layout: 3 SSBOs (bindings 0..2) for the compute stage. }
  FillChar(Bindings, SizeOf(Bindings), 0);
  for B := 0 to 2 do
  begin
    Bindings[B].binding := UInt32(B);
    Bindings[B].descriptorType := VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    Bindings[B].descriptorCount := 1;
    Bindings[B].stageFlags := VK_SHADER_STAGE_COMPUTE_BIT;
  end;
  FillChar(SetLayoutCI, SizeOf(SetLayoutCI), 0);
  SetLayoutCI.sType := VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
  SetLayoutCI.bindingCount := 3;
  SetLayoutCI.pBindings := @Bindings[0];
  VkCheck(FProcs.vkCreateDescriptorSetLayout(FDevice, @SetLayoutCI, nil, @FDescriptorSetLayout), 'vkCreateDescriptorSetLayout');

  { Pipeline layout: 1 descriptor set + the 32-byte push constant block. }
  FillChar(PushConstantRange, SizeOf(PushConstantRange), 0);
  PushConstantRange.stageFlags := VK_SHADER_STAGE_COMPUTE_BIT;
  PushConstantRange.offset := 0;
  PushConstantRange.size := SizeOf(TVulkanPushConstants); // 32
  FillChar(PipelineLayoutCI, SizeOf(PipelineLayoutCI), 0);
  PipelineLayoutCI.sType := VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
  PipelineLayoutCI.setLayoutCount := 1;
  PipelineLayoutCI.pSetLayouts := @FDescriptorSetLayout;
  PipelineLayoutCI.pushConstantRangeCount := 1;
  PipelineLayoutCI.pPushConstantRanges := @PushConstantRange;
  VkCheck(FProcs.vkCreatePipelineLayout(FDevice, @PipelineLayoutCI, nil, @FPipelineLayout), 'vkCreatePipelineLayout');

  { Shader module from the (embedded or shaderc-compiled) SPIR-V. }
  FillChar(ShaderModuleCI, SizeOf(ShaderModuleCI), 0);
  ShaderModuleCI.sType := VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
  ShaderModuleCI.codeSize := Length(ShaderCode);
  ShaderModuleCI.pCode := Pointer(ShaderCode);
  VkCheck(FProcs.vkCreateShaderModule(FDevice, @ShaderModuleCI, nil, @FShaderModule), 'vkCreateShaderModule');

  { Compute pipeline. }
  FillChar(StageCI, SizeOf(StageCI), 0);
  StageCI.sType := VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
  StageCI.stage := VK_SHADER_STAGE_COMPUTE_BIT;
  StageCI.module := FShaderModule;
  StageCI.pName := 'main';
  FillChar(ComputePipelineCI, SizeOf(ComputePipelineCI), 0);
  ComputePipelineCI.sType := VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
  ComputePipelineCI.stage := StageCI;
  ComputePipelineCI.layout := FPipelineLayout;
  VkCheck(FProcs.vkCreateComputePipelines(FDevice, 0, 1, @ComputePipelineCI, nil, @FPipeline), 'vkCreateComputePipelines');

  { Descriptor pool + set. }
  FillChar(PoolSize, SizeOf(PoolSize), 0);
  PoolSize.descriptorType := VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
  PoolSize.descriptorCount := 3;
  FillChar(PoolCI, SizeOf(PoolCI), 0);
  PoolCI.sType := VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
  PoolCI.maxSets := 1;
  PoolCI.poolSizeCount := 1;
  PoolCI.pPoolSizes := @PoolSize;
  VkCheck(FProcs.vkCreateDescriptorPool(FDevice, @PoolCI, nil, @FDescriptorPool), 'vkCreateDescriptorPool');

  FillChar(SetAI, SizeOf(SetAI), 0);
  SetAI.sType := VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
  SetAI.descriptorPool := FDescriptorPool;
  SetAI.descriptorSetCount := 1;
  SetAI.pSetLayouts := @FDescriptorSetLayout;
  VkCheck(FProcs.vkAllocateDescriptorSets(FDevice, @SetAI, @FDescriptorSet), 'vkAllocateDescriptorSets');
end;

procedure TDataSetVulkanFilter.CreateBuffers;
var
  BufferCI: TVkBufferCreateInfo;
  MemReq: TVkMemoryRequirements;
  MemAI: TVkMemoryAllocateInfo;
  MemProps: TVkPhysicalDeviceMemoryProperties;
  MemType: UInt32;
  BufferInfos: array[0..2] of TVkDescriptorBufferInfo;
  W: Integer;
  Writes: array[0..2] of TVkWriteDescriptorSet;
begin
  { Helper closures over the three (buffer, memory, map) triples are expanded
    inline three times below: Input SSBO (binding 0), Output SSBO (binding 1),
    Atomic Counter SSBO (binding 2). All host-visible + host-coherent so no
    explicit barriers or flush/invalidate calls are needed. }

  FillChar(MemProps, SizeOf(MemProps), 0);
  FProcs.vkGetPhysicalDeviceMemoryProperties(FPhysicalDevice, @MemProps);

  // --- Input SSBO (binding 0): rows uploaded in Attach(); starts empty (32B) ---
  FillChar(BufferCI, SizeOf(BufferCI), 0);
  BufferCI.sType := VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
  BufferCI.size := SizeOf(TGPUDataRow);
  BufferCI.usage := VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
  BufferCI.sharingMode := VK_SHARING_MODE_EXCLUSIVE;
  VkCheck(FProcs.vkCreateBuffer(FDevice, @BufferCI, nil, @FInputBuffer), 'vkCreateBuffer(input)');

  FillChar(MemReq, SizeOf(MemReq), 0);
  FProcs.vkGetBufferMemoryRequirements(FDevice, FInputBuffer, @MemReq);
  MemType := FindMemoryType(MemReq.memoryTypeBits, MemProps, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT or VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);

  FillChar(MemAI, SizeOf(MemAI), 0);
  MemAI.sType := VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
  MemAI.allocationSize := MemReq.size;
  MemAI.memoryTypeIndex := MemType;
  VkCheck(FProcs.vkAllocateMemory(FDevice, @MemAI, nil, @FInputMemory), 'vkAllocateMemory(input)');
  VkCheck(FProcs.vkBindBufferMemory(FDevice, FInputBuffer, FInputMemory, 0), 'vkBindBufferMemory(input)');
  VkCheck(FProcs.vkMapMemory(FDevice, FInputMemory, 0, VK_WHOLE_SIZE, 0, @FInputMapped), 'vkMapMemory(input)');

  // --- Output SSBO (binding 1): hitRecNos, MaxResults * Int32 ---
  FillChar(BufferCI, SizeOf(BufferCI), 0);
  BufferCI.sType := VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
  BufferCI.size := UInt64(FMaxResults) * SizeOf(Int32);
  BufferCI.usage := VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
  BufferCI.sharingMode := VK_SHARING_MODE_EXCLUSIVE;
  VkCheck(FProcs.vkCreateBuffer(FDevice, @BufferCI, nil, @FOutputBuffer), 'vkCreateBuffer(output)');

  FillChar(MemReq, SizeOf(MemReq), 0);
  FProcs.vkGetBufferMemoryRequirements(FDevice, FOutputBuffer, @MemReq);
  MemType := FindMemoryType(MemReq.memoryTypeBits, MemProps, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT or VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);

  FillChar(MemAI, SizeOf(MemAI), 0);
  MemAI.sType := VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
  MemAI.allocationSize := MemReq.size;
  MemAI.memoryTypeIndex := MemType;
  VkCheck(FProcs.vkAllocateMemory(FDevice, @MemAI, nil, @FOutputMemory), 'vkAllocateMemory(output)');
  VkCheck(FProcs.vkBindBufferMemory(FDevice, FOutputBuffer, FOutputMemory, 0), 'vkBindBufferMemory(output)');
  VkCheck(FProcs.vkMapMemory(FDevice, FOutputMemory, 0, VK_WHOLE_SIZE, 0, @FOutputMapped), 'vkMapMemory(output)');

  // --- Atomic Counter SSBO (binding 2): matchCount + maxOut (2 x UInt32) ---
  FillChar(BufferCI, SizeOf(BufferCI), 0);
  BufferCI.sType := VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
  BufferCI.size := 2 * SizeOf(UInt32);
  BufferCI.usage := VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
  BufferCI.sharingMode := VK_SHARING_MODE_EXCLUSIVE;
  VkCheck(FProcs.vkCreateBuffer(FDevice, @BufferCI, nil, @FCounterBuffer), 'vkCreateBuffer(counter)');

  FillChar(MemReq, SizeOf(MemReq), 0);
  FProcs.vkGetBufferMemoryRequirements(FDevice, FCounterBuffer, @MemReq);
  MemType := FindMemoryType(MemReq.memoryTypeBits, MemProps, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT or VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);

  FillChar(MemAI, SizeOf(MemAI), 0);
  MemAI.sType := VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
  MemAI.allocationSize := MemReq.size;
  MemAI.memoryTypeIndex := MemType;
  VkCheck(FProcs.vkAllocateMemory(FDevice, @MemAI, nil, @FCounterMemory), 'vkAllocateMemory(counter)');
  VkCheck(FProcs.vkBindBufferMemory(FDevice, FCounterBuffer, FCounterMemory, 0), 'vkBindBufferMemory(counter)');
  VkCheck(FProcs.vkMapMemory(FDevice, FCounterMemory, 0, VK_WHOLE_SIZE, 0, @FCounterMapped), 'vkMapMemory(counter)');

  { Bind the three SSBOs to descriptor set slots 0..2. }
  FillChar(BufferInfos, SizeOf(BufferInfos), 0);
  BufferInfos[0].buffer := FInputBuffer;
  BufferInfos[0].offset := 0;
  BufferInfos[0].range := VK_WHOLE_SIZE;
  BufferInfos[1].buffer := FOutputBuffer;
  BufferInfos[1].offset := 0;
  BufferInfos[1].range := VK_WHOLE_SIZE;
  BufferInfos[2].buffer := FCounterBuffer;
  BufferInfos[2].offset := 0;
  BufferInfos[2].range := VK_WHOLE_SIZE;

  FillChar(Writes, SizeOf(Writes), 0);
  for W := 0 to 2 do
  begin
    Writes[W].sType := VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
    Writes[W].dstSet := FDescriptorSet;
    Writes[W].dstBinding := UInt32(W);
    Writes[W].descriptorCount := 1;
    Writes[W].descriptorType := VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    Writes[W].pBufferInfo := @BufferInfos[W];
  end;
  FProcs.vkUpdateDescriptorSets(FDevice, 3, @Writes[0], 0, nil);
end;

{ ====================== TDataSetVulkanFilter impl ======================== }

procedure TDataSetVulkanFilter.CleanupVulkan;
begin
  if FDevice <> 0 then
  begin
    if FQueue <> 0 then
      FProcs.vkQueueWaitIdle(FQueue);

    if FInputMapped <> nil then
    begin
      FProcs.vkUnmapMemory(FDevice, FInputMemory);
      FInputMapped := nil;
    end;
    if FOutputMapped <> nil then
    begin
      FProcs.vkUnmapMemory(FDevice, FOutputMemory);
      FOutputMapped := nil;
    end;
    if FCounterMapped <> nil then
    begin
      FProcs.vkUnmapMemory(FDevice, FCounterMemory);
      FCounterMapped := nil;
    end;

    if FInputBuffer <> 0 then
      FProcs.vkDestroyBuffer(FDevice, FInputBuffer, nil);
    if FOutputBuffer <> 0 then
      FProcs.vkDestroyBuffer(FDevice, FOutputBuffer, nil);
    if FCounterBuffer <> 0 then
      FProcs.vkDestroyBuffer(FDevice, FCounterBuffer, nil);
    if FInputMemory <> 0 then
      FProcs.vkFreeMemory(FDevice, FInputMemory, nil);
    if FOutputMemory <> 0 then
      FProcs.vkFreeMemory(FDevice, FOutputMemory, nil);
    if FCounterMemory <> 0 then
      FProcs.vkFreeMemory(FDevice, FCounterMemory, nil);

    if FCommandPool <> 0 then
      FProcs.vkDestroyCommandPool(FDevice, FCommandPool, nil);
    if FPipeline <> 0 then
      FProcs.vkDestroyPipeline(FDevice, FPipeline, nil);
    if FShaderModule <> 0 then
      FProcs.vkDestroyShaderModule(FDevice, FShaderModule, nil);
    if FPipelineLayout <> 0 then
      FProcs.vkDestroyPipelineLayout(FDevice, FPipelineLayout, nil);
    if FDescriptorSetLayout <> 0 then
      FProcs.vkDestroyDescriptorSetLayout(FDevice, FDescriptorSetLayout, nil);
    if FDescriptorPool <> 0 then
      FProcs.vkDestroyDescriptorPool(FDevice, FDescriptorPool, nil);

    FProcs.vkDestroyDevice(FDevice, nil);
    FDevice := 0;
  end;
  if FInstance <> 0 then
  begin
    FProcs.vkDestroyInstance(FInstance, nil);
    FInstance := 0;
  end;
  FInitialized := False;
end;

class procedure TDataSetVulkanFilter.PackText16(const AText: string; out P0, P1, P2, P3: UInt32);
var
  Upper: string;
  I, Len, WordIdx, Shift: Integer;
  Ch: Byte;
begin
  P0 := 0;
  P1 := 0;
  P2 := 0;
  P3 := 0;
  Upper := UpperCase(Trim(AText));
  Len := Length(Upper);
  if Len > 16 then
    Len := 16;
  // Pack up to 16 uppercase ASCII characters into 4x 32-bit unsigned integers
  for I := 1 to Len do
  begin
    if Ord(Upper[I]) <= 255 then
      Ch := Byte(Ord(Upper[I]))
    else
      Ch := Ord('?');
    WordIdx := (I - 1) shr 2;
    Shift := ((I - 1) and 3) * 8;
    case WordIdx of
      0:
        P0 := P0 or (UInt32(Ch) shl Shift);
      1:
        P1 := P1 or (UInt32(Ch) shl Shift);
      2:
        P2 := P2 or (UInt32(Ch) shl Shift);
      3:
        P3 := P3 or (UInt32(Ch) shl Shift);
    end;
  end;
end;

procedure TDataSetVulkanFilter.Attach(ADataSet: TDataSet; const ACatField, AAmountField, ATextField: string);
var
  Rows: array of TGPUDataRow;
  FldCat, FldAmount, FldText: TField;
  Idx: Integer;
  Bm: TBookmark;
  BufferCI: TVkBufferCreateInfo;
  MemReq: TVkMemoryRequirements;
  MemAI: TVkMemoryAllocateInfo;
  MemProps: TVkPhysicalDeviceMemoryProperties;
  MemType: UInt32;
begin
  if not FInitialized then
    Exit;

  ADataSet.DisableControls;
  Bm := ADataSet.GetBookmark;
  try
    FRowCount := ADataSet.RecordCount;
    SetLength(Rows, FRowCount);

    FldCat := ADataSet.FieldByName(ACatField);
    FldAmount := ADataSet.FieldByName(AAmountField);
    FldText := ADataSet.FieldByName(ATextField);

    // Iterate through the DataSet once and pack all rows into a flat 32-byte structure
    Idx := 0;
    ADataSet.First;
    while not ADataSet.Eof do
    begin
      if Idx >= Length(Rows) then
        SetLength(Rows, Length(Rows) + 65536);

      Rows[Idx].RecNo := Idx + 1;
      Rows[Idx].Category := FldCat.AsInteger;
      Rows[Idx].Amount := FldAmount.AsFloat;
      Rows[Idx].Reserved := 0;
      PackText16(FldText.AsString, Rows[Idx].TextPack0, Rows[Idx].TextPack1, Rows[Idx].TextPack2, Rows[Idx].TextPack3);

      Inc(Idx);
      ADataSet.Next;
    end;
    FRowCount := Idx;

    { (Re)create the input SSBO sized for the actual row count and upload the
      flattened rows into VRAM in one memcpy through the persistent mapping. }
    if FInputBuffer <> 0 then
    begin
      if FInputMapped <> nil then
      begin
        FProcs.vkUnmapMemory(FDevice, FInputMemory);
        FInputMapped := nil;
      end;
      FProcs.vkDestroyBuffer(FDevice, FInputBuffer, nil);
      FInputBuffer := 0;
    end;
    if FInputMemory <> 0 then
    begin
      FProcs.vkFreeMemory(FDevice, FInputMemory, nil);
      FInputMemory := 0;
    end;

    FillChar(MemProps, SizeOf(MemProps), 0);
    FProcs.vkGetPhysicalDeviceMemoryProperties(FPhysicalDevice, @MemProps);

    FillChar(BufferCI, SizeOf(BufferCI), 0);
    BufferCI.sType := VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
    if FRowCount > 0 then
      BufferCI.size := UInt64(FRowCount) * SizeOf(TGPUDataRow)
    else
      BufferCI.size := SizeOf(TGPUDataRow); // keep a valid nonzero buffer
    BufferCI.usage := VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    BufferCI.sharingMode := VK_SHARING_MODE_EXCLUSIVE;
    VkCheck(FProcs.vkCreateBuffer(FDevice, @BufferCI, nil, @FInputBuffer), 'vkCreateBuffer(input upload)');

    FillChar(MemReq, SizeOf(MemReq), 0);
    FProcs.vkGetBufferMemoryRequirements(FDevice, FInputBuffer, @MemReq);
    MemType := FindMemoryType(MemReq.memoryTypeBits, MemProps, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT or VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);

    FillChar(MemAI, SizeOf(MemAI), 0);
    MemAI.sType := VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    MemAI.allocationSize := MemReq.size;
    MemAI.memoryTypeIndex := MemType;
    VkCheck(FProcs.vkAllocateMemory(FDevice, @MemAI, nil, @FInputMemory), 'vkAllocateMemory(input upload)');
    VkCheck(FProcs.vkBindBufferMemory(FDevice, FInputBuffer, FInputMemory, 0), 'vkBindBufferMemory(input upload)');
    VkCheck(FProcs.vkMapMemory(FDevice, FInputMemory, 0, VK_WHOLE_SIZE, 0, @FInputMapped), 'vkMapMemory(input upload)');

    if FRowCount > 0 then
      Move(Rows[0], FInputMapped^, UInt64(FRowCount) * SizeOf(TGPUDataRow));

    { Rebind the new input buffer to descriptor slot 0. }
    RebindInputDescriptor;
  finally
    if ADataSet.BookmarkValid(Bm) then
      ADataSet.GotoBookmark(Bm);
    ADataSet.FreeBookmark(Bm);
    ADataSet.EnableControls;
  end;
end;

procedure TDataSetVulkanFilter.RebindInputDescriptor;
var
  BufferInfo: TVkDescriptorBufferInfo;
  Write: TVkWriteDescriptorSet;
begin
  FillChar(BufferInfo, SizeOf(BufferInfo), 0);
  BufferInfo.buffer := FInputBuffer;
  BufferInfo.offset := 0;
  BufferInfo.range := VK_WHOLE_SIZE;
  FillChar(Write, SizeOf(Write), 0);
  Write.sType := VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
  Write.dstSet := FDescriptorSet;
  Write.dstBinding := 0;
  Write.descriptorCount := 1;
  Write.descriptorType := VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
  Write.pBufferInfo := @BufferInfo;
  FProcs.vkUpdateDescriptorSets(FDevice, 1, @Write, 0, nil);
end;

function TDataSetVulkanFilter.Filter(const ASearchText: string; ACategory: Integer; AMinAmount: Single; out ATotalMatches: Integer): TArray<Integer>;
var
  CountVal, MaxVal: UInt32;
  SP0, SP1, SP2, SP3: UInt32;
  CleanSearch: string;
  SearchLen, Groups, CopyCount: Integer;
  PC: TVulkanPushConstants;
  BeginInfo: TVkCommandBufferBeginInfo;
  SubmitInfo: TVkSubmitInfo;
  HitRecNos: PInt32;
begin
  ATotalMatches := 0;
  Result := nil;
  if (not FInitialized) or (FRowCount <= 0) then
    Exit;

  // Reset atomic match counter (binding 2) through the persistent mapping
  CountVal := 0;
  MaxVal := UInt32(FMaxResults);
  Move(CountVal, FCounterMapped^, SizeOf(UInt32));
  Move(MaxVal, Pointer(NativeUInt(FCounterMapped) + SizeOf(UInt32))^, SizeOf(UInt32));

  CleanSearch := UpperCase(Trim(ASearchText));
  SearchLen := Length(CleanSearch);
  if SearchLen > 16 then
    SearchLen := 16;
  PackText16(CleanSearch, SP0, SP1, SP2, SP3);

  FillChar(PC, SizeOf(PC), 0);
  PC.RowCount := FRowCount;
  PC.TargetCategory := ACategory;
  PC.MinAmount := AMinAmount;
  PC.SearchLen := SearchLen;
  PC.SearchPack[0] := SP0;
  PC.SearchPack[1] := SP1;
  PC.SearchPack[2] := SP2;
  PC.SearchPack[3] := SP3;

  VkCheck(FProcs.vkResetCommandBuffer(FCommandBuffer, 0), 'vkResetCommandBuffer');
  FillChar(BeginInfo, SizeOf(BeginInfo), 0);
  BeginInfo.sType := VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
  BeginInfo.flags := VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
  VkCheck(FProcs.vkBeginCommandBuffer(FCommandBuffer, @BeginInfo), 'vkBeginCommandBuffer');

  FProcs.vkCmdBindPipeline(FCommandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, FPipeline);
  FProcs.vkCmdBindDescriptorSets(FCommandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, FPipelineLayout, 0, 1, @FDescriptorSet, 0, nil);
  FProcs.vkCmdPushConstants(FCommandBuffer, FPipelineLayout, VK_SHADER_STAGE_COMPUTE_BIT, 0, SizeOf(TVulkanPushConstants), @PC);
  Groups := (FRowCount + 255) div 256;
  FProcs.vkCmdDispatch(FCommandBuffer, Groups, 1, 1);
  VkCheck(FProcs.vkEndCommandBuffer(FCommandBuffer), 'vkEndCommandBuffer');

  FillChar(SubmitInfo, SizeOf(SubmitInfo), 0);
  SubmitInfo.sType := VK_STRUCTURE_TYPE_SUBMIT_INFO;
  SubmitInfo.commandBufferCount := 1;
  SubmitInfo.pCommandBuffers := @FCommandBuffer;
  VkCheck(FProcs.vkQueueSubmit(FQueue, 1, @SubmitInfo, 0), 'vkQueueSubmit');
  VkCheck(FProcs.vkQueueWaitIdle(FQueue), 'vkQueueWaitIdle');

  // Read back total match count and matching row indices
  Move(FCounterMapped^, CountVal, SizeOf(UInt32));
  ATotalMatches := Integer(CountVal);
  CopyCount := ATotalMatches;
  if CopyCount > FMaxResults then
    CopyCount := FMaxResults;
  if CopyCount > 0 then
  begin
    SetLength(Result, CopyCount);
    HitRecNos := PInt32(FOutputMapped);
    Move(HitRecNos^, Pointer(Result)^, CopyCount * SizeOf(Int32));
  end;
end;


{ Local helper: pick a memory type satisfying all requested property bits.
  AtypeBits is VkMemoryRequirements::memoryTypeBits (allowed types),
  AMemProps the physical device's memory properties, AProps the wanted
  VkMemoryPropertyFlags combination (host-visible + host-coherent here). }
function FindMemoryType(AtypeBits: UInt32; const AMemProps: TVkPhysicalDeviceMemoryProperties; AProps: UInt32): UInt32;
var
  I: UInt32;
begin
  if AMemProps.memoryTypeCount = 0 then
    raise Exception.Create('Physical device reports no Vulkan memory types.');
  I := 0;
  // UInt32 loop bound avoids the W1023 signed/unsigned mixing warning
  while I < AMemProps.memoryTypeCount do
  begin
    if ((AtypeBits and (UInt32(1) shl I)) <> 0) and ((AMemProps.memoryTypes[I].propertyFlags and AProps) = AProps) then
      Exit(I);
    Inc(I);
  end;
  raise Exception.Create('No host-visible/coherent Vulkan memory type found.');
end;

end.

