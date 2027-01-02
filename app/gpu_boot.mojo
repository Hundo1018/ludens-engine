"""The shell's adapter and device, asked for over several frames as wgpu-mojo's `GPUBoot` does (a browser answers only after the
frame has returned), with the compressed texture format the device offers (ludens-engine #312).

A device has a feature only if it was asked for, and asking for one the adapter lacks gives no device at all. wgpu-mojo's web
host cannot say what the adapter has, so the formats are asked for one after another: ASTC (phones, Apple), BC7 (desktops), ETC2
(older phones), and then none. A refused request leaves the adapter usable: WebGPU checks the features before it spends it."""
from game.ktx2 import TextureFormat
from wgpu import WGPUFeatureName
from wgpu.adapter import Adapter, DeviceRequest
from wgpu.device import Device
from wgpu.instance import AdapterRequest, Instance


def texture_features(format: TextureFormat) -> List[UInt32]:
    """What a device must be asked for to sample textures of `format`."""
    match format:
        case .rgba8:
            return []
        case .astc:
            return [WGPUFeatureName.TextureCompressionASTC]
        case .bc7:
            return [WGPUFeatureName.TextureCompressionBC]
        case .etc2:
            return [WGPUFeatureName.TextureCompressionETC2]


def _after(format: TextureFormat) -> TextureFormat:
    """The format to ask for when `format` was refused."""
    if format == TextureFormat.astc:
        return TextureFormat.bc7
    return TextureFormat.etc2 if format == TextureFormat.bc7 else TextureFormat.rgba8


struct EngineBoot(Movable):
    var instance: Instance
    var texture_format: TextureFormat  # what compressed textures become on this device; `rgba8` when it samples none of them
    var _adapter_req: Optional[AdapterRequest]
    var _adapter: Optional[Adapter]
    var _device_req: Optional[DeviceRequest]
    var _device: Optional[Device]
    var _label: String

    def __init__(out self, label: String, first: TextureFormat = TextureFormat.astc) raises:
        """`first`: the format asked for first; what comes before it in the order is not tried."""
        self.instance = Instance()
        self.texture_format = first
        self._adapter_req = self.instance.request_adapter_async()
        self._adapter = None
        self._device_req = None
        self._device = None
        self._label = label

    def __init__(out self, *, deinit move: Self):
        self.instance = move.instance^
        self.texture_format = move.texture_format
        self._adapter_req = move._adapter_req^
        self._adapter = move._adapter^
        self._device_req = move._device_req^
        self._device = move._device^
        self._label = move._label^

    def _ask(mut self) raises:
        self._device_req = self._adapter.value().request_device_async(self._label, texture_features(self.texture_format))

    def step(mut self) raises -> Bool:
        """Advance without waiting. True once the device is there; raises when the adapter gives none, even without features."""
        if self._device:
            return True
        if self._adapter_req and self._adapter_req.value().ready():
            var req = self._adapter_req.take()
            self._adapter = req.take()
            self._ask()
        while self._device_req and self._device_req.value().ready():
            var req = self._device_req.take()
            try:
                self._device = req.take()
            except e:
                if self.texture_format == TextureFormat.rgba8:
                    raise e^
                self.texture_format = _after(self.texture_format)
                self._ask()
        return Bool(self._device)

    def adapter(ref self) raises -> ref [origin_of(self._adapter.value())] Adapter:
        if not self._adapter:
            raise Error("EngineBoot: no adapter yet; call step() until it returns True")
        return self._adapter.value()

    def device(ref self) raises -> ref [origin_of(self._device.value())] Device:
        if not self._device:
            raise Error("EngineBoot: no device yet; call step() until it returns True")
        return self._device.value()
