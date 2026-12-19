"""Location sinks: the real iPhone (through pymobiledevice3) and a dry-run stand-in.

How the iPhone side works:
  * pair with the phone over usbmux (the phone shows "Trust This Computer?" the first time);
  * check Developer Mode (iOS 16+);
  * iOS 17+: open a no-root userspace RSD tunnel, mount the personalized Developer Disk Image
    (needs internet the first time, to fetch and personalize it), then keep one DVT
    LocationSimulation channel open and send it a coordinate every second;
  * iOS < 17: mount the classic DDI and use the ``com.apple.dt.simulatelocation`` service.

pymobiledevice3 is imported lazily so the dry-run mode and the tests don't need it.
"""

from __future__ import annotations

import asyncio
import logging
import time
from contextlib import AsyncExitStack
from typing import Any, Optional

from .player import ErrorCode

log = logging.getLogger(__name__)

RECONNECT_INTERVAL_S = 3.0
PAIR_TIMEOUT_S = 120.0


class DeviceError(Exception):
    def __init__(self, code: ErrorCode, message: str) -> None:
        super().__init__(message)
        self.code = code


class DryRunSink:
    """Logs coordinates instead of sending them anywhere. For trying things out without a phone."""

    backend = "dry-run"

    def __init__(self, verbose: bool = True) -> None:
        self.verbose = verbose
        self.last: Optional[tuple[float, float]] = None
        self.count = 0
        self.cleared = False

    @property
    def info(self) -> Optional[dict]:
        return {"name": "Dry run", "ios": None, "udid": None, "model": None}

    async def connect(self) -> dict:
        return self.info  # type: ignore[return-value]

    async def set(self, lat: float, lng: float) -> None:
        self.last = (lat, lng)
        self.count += 1
        self.cleared = False
        if self.verbose:
            log.info("simulate %.6f, %.6f", lat, lng)

    async def clear(self) -> None:
        self.cleared = True
        if self.verbose:
            log.info("simulation cleared")

    async def close(self) -> None:
        pass


class IPhoneSink:
    """Simulated location on a USB-connected iPhone. Reconnects by itself after a cable wiggle."""

    def __init__(self, udid: Optional[str] = None, use_tunneld: bool = False) -> None:
        self.udid = udid
        self.use_tunneld = use_tunneld
        self.backend = "none"
        self.info: Optional[dict] = None
        self._stack: Optional[AsyncExitStack] = None
        self._sim: Any = None
        self._lock = asyncio.Lock()
        self._next_attempt = 0.0
        self.last_error: Optional[DeviceError] = None

    @property
    def connected(self) -> bool:
        return self._sim is not None

    async def connect(self) -> dict:
        """Connect now, raising DeviceError with a user-actionable code on failure."""
        async with self._lock:
            if self._sim is None:
                await self._connect_locked()
            assert self.info is not None
            return self.info

    async def set(self, lat: float, lng: float) -> None:
        sim = await self._ensure()
        try:
            await sim.set(lat, lng)
        except asyncio.CancelledError:
            raise
        except Exception as e:
            await self._drop(f"set failed: {e!r}")
            raise DeviceError(ErrorCode.DEVICE_LOST, str(e)) from e

    async def clear(self) -> None:
        if self._sim is None:
            return
        try:
            await self._sim.clear()
        except Exception as e:
            await self._drop(f"clear failed: {e!r}")
            raise

    async def close(self) -> None:
        async with self._lock:
            await self._teardown()

    # ------------------------------------------------------------------ internals

    async def _ensure(self) -> Any:
        if self._sim is not None:
            return self._sim
        async with self._lock:
            if self._sim is not None:
                return self._sim
            now = time.monotonic()
            if now < self._next_attempt:
                raise self.last_error or DeviceError(ErrorCode.DEVICE_LOST, "device not connected")
            self._next_attempt = now + RECONNECT_INTERVAL_S
            await self._connect_locked()
            return self._sim

    async def _connect_locked(self) -> None:
        try:
            await self._open()
            self.last_error = None
        except DeviceError as e:
            self.last_error = e
            await self._teardown()
            raise
        except Exception as e:
            err = _classify(e)
            self.last_error = err
            await self._teardown()
            raise err from e

    async def _open(self) -> None:
        from pymobiledevice3.exceptions import AlreadyMountedError
        from pymobiledevice3.lockdown import create_using_usbmux
        from pymobiledevice3.services.mobile_image_mounter import auto_mount

        stack = AsyncExitStack()
        self._stack = stack

        lockdown = await create_using_usbmux(serial=self.udid, autopair=True, pair_timeout=PAIR_TIMEOUT_S)
        stack.push_async_callback(lockdown.close)
        version = lockdown.product_version
        major = _major(version)
        self.info = {
            "name": lockdown.display_name or lockdown.all_values.get("DeviceName"),
            "ios": version,
            "udid": lockdown.udid,
            "model": lockdown.all_values.get("ProductType"),
        }
        log.info("connected to %s (iOS %s)", self.info["name"], version)

        if major >= 16 and not await lockdown.get_developer_mode_status():
            raise DeviceError(
                ErrorCode.DEVELOPER_MODE_OFF,
                "Developer Mode is off. Turn it on in Settings > Privacy & Security > Developer Mode "
                "(run `pymobiledevice3 amfi reveal-developer-mode` if the option is missing), then restart the phone.",
            )

        if major >= 17:
            provider = await self._open_rsd(stack, lockdown.udid)
        else:
            provider = lockdown

        try:
            await auto_mount(provider)
            log.info("developer disk image mounted")
        except AlreadyMountedError:
            log.debug("developer disk image already mounted")
        except Exception as e:
            raise DeviceError(
                ErrorCode.DDI_MOUNT_FAILED,
                f"Could not mount the Developer Disk Image ({e}). The first mount needs an internet connection.",
            ) from e

        if major >= 17:
            from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
            from pymobiledevice3.services.dvt.instruments.location_simulation import LocationSimulation

            dvt = await stack.enter_async_context(DvtProvider(provider))
            self._sim = await stack.enter_async_context(LocationSimulation(dvt))
            self.backend = "dvt"
        else:
            from pymobiledevice3.services.simulate_location import DtSimulateLocation

            self._sim = DtSimulateLocation(lockdown)
            self.backend = "legacy"
        log.info("location simulation ready (%s)", self.backend)

    async def _open_rsd(self, stack: AsyncExitStack, udid: Optional[str]) -> Any:
        if self.use_tunneld:
            from pymobiledevice3.tunneld.api import get_tunneld_device_by_udid

            rsd = await get_tunneld_device_by_udid(udid or "")
            if rsd is None:
                raise DeviceError(
                    ErrorCode.TUNNEL_FAILED,
                    "tunneld has no tunnel for this phone. Start it with `sudo pymobiledevice3 remote tunneld`.",
                )
            stack.push_async_callback(rsd.close)
            return rsd

        from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

        tunnel = UserspaceRsdTunnel(serial=udid)
        try:
            rsd = await tunnel.aopen()
        except Exception as e:
            await tunnel.aclose()
            raise DeviceError(
                ErrorCode.TUNNEL_FAILED,
                f"Could not open the developer tunnel ({e}). iOS 17.0-17.3 needs `--tunneld`; "
                "iOS 17.4+ should work as is.",
            ) from e
        stack.push_async_callback(tunnel.aclose)
        return rsd

    async def _drop(self, why: str) -> None:
        log.warning("lost the phone (%s); will reconnect", why)
        async with self._lock:
            await self._teardown()
            self._next_attempt = time.monotonic() + RECONNECT_INTERVAL_S

    async def _teardown(self) -> None:
        self._sim = None
        self.backend = "none"
        stack, self._stack = self._stack, None
        if stack is not None:
            try:
                await stack.aclose()
            except Exception as e:
                log.debug("teardown: %r", e)


def _major(version: str) -> int:
    try:
        return int(version.split(".")[0])
    except (ValueError, IndexError):
        return 0


def _classify(e: Exception) -> DeviceError:
    """Map pymobiledevice3 exceptions to codes the app can explain."""
    name = type(e).__name__
    if name in ("NoDeviceConnectedError", "DeviceNotFoundError", "ConnectionFailedError", "MuxException"):
        return DeviceError(
            ErrorCode.DEVICE_NOT_FOUND,
            "No iPhone found. Plug it in and unlock it. On Windows, install Apple Devices (or iTunes) "
            "for the USB driver; on Linux, install and start usbmuxd.",
        )
    if name in ("NotPairedError", "PairingError", "UserDeniedPairingError", "PairingDialogResponsePendingError",
                "PasswordRequiredError", "InvalidHostIDError"):
        return DeviceError(
            ErrorCode.NOT_PAIRED,
            "The iPhone hasn't trusted this computer yet. Unlock it and tap Trust when asked.",
        )
    if name == "DeveloperModeIsNotEnabledError":
        return DeviceError(ErrorCode.DEVELOPER_MODE_OFF, "Developer Mode is off on the iPhone.")
    return DeviceError(ErrorCode.DEVICE_LOST, f"{name}: {e}")
