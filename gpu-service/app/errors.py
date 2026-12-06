"""Errores del servicio con código estable, mensaje claro y estado HTTP."""
from __future__ import annotations


class ServiceError(Exception):
    def __init__(self, code: str, message: str, http_status: int = 400, details: dict | None = None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.http_status = http_status
        self.details = details or {}

    def to_dict(self) -> dict:
        d = {"code": self.code, "message": self.message}
        if self.details:
            d["details"] = self.details
        return d


class GpuUnavailableError(ServiceError):
    """No hay GPU/driver/PyCUDA utilizable. Nunca se sustituye por CPU."""

    def __init__(self, message: str, details: dict | None = None):
        super().__init__("GPU_UNAVAILABLE", message, 503, details)


class GpuProcessingError(ServiceError):
    """Fallo durante el procesamiento en GPU (memoria, lanzamiento, etc.).

    ``fatal=True`` indica que el contexto CUDA puede haber quedado inutilizable
    y debe recrearse antes de atender la siguiente solicitud.
    """

    def __init__(self, code: str, message: str, details: dict | None = None,
                 fatal: bool = False, launched: bool = False):
        super().__init__(code, message, 500, details)
        self.fatal = fatal
        self.launched = launched
