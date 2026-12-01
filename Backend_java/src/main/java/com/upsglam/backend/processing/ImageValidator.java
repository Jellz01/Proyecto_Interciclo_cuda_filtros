package com.upsglam.backend.processing;

import com.upsglam.backend.common.ApiException;
import com.upsglam.backend.config.AppProperties;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Component;

import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.stream.ImageInputStream;
import java.io.ByteArrayInputStream;
import java.util.Iterator;
import java.util.List;

/**
 * Valida el formato REAL (firma/magic bytes, no la extensión ni el Content-Type declarado),
 * el tamaño en bytes y las dimensiones leyendo solo la cabecera (sin decodificar la imagen).
 * Se invoca en Schedulers.boundedElastic() porque ImageIO es bloqueante.
 */
@Component
public class ImageValidator {
    private final AppProperties.Processing cfg;

    public ImageValidator(AppProperties props) { this.cfg = props.processing(); }

    public record ImageInfo(String mime, String ext, int width, int height, int bytes) {}

    public ImageInfo validate(byte[] data) {
        if (data == null || data.length == 0) {
            throw ApiException.badRequest("EMPTY_FILE", "No se recibió ningún archivo o está vacío");
        }
        if (data.length > cfg.maxImageBytes()) {
            throw new ApiException(HttpStatus.PAYLOAD_TOO_LARGE, "FILE_TOO_LARGE",
                    "La imagen pesa " + data.length + " bytes; el máximo es " + cfg.maxImageBytes() + " bytes",
                    java.util.Map.of("maxBytes", cfg.maxImageBytes(), "bytes", data.length));
        }
        String mime, ext;
        if (isPng(data)) { mime = "image/png"; ext = "png"; }
        else if (isJpeg(data)) { mime = "image/jpeg"; ext = "jpg"; }
        else throw new ApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "INVALID_IMAGE_FORMAT",
                    "Formato no válido: solo se aceptan imágenes PNG o JPEG reales");

        int w, h;
        try (ImageInputStream in = ImageIO.createImageInputStream(new ByteArrayInputStream(data))) {
            Iterator<ImageReader> readers = ImageIO.getImageReaders(in);
            if (!readers.hasNext()) throw new IllegalStateException("sin lector");
            ImageReader reader = readers.next();
            try {
                reader.setInput(in, true, true);
                w = reader.getWidth(0);
                h = reader.getHeight(0);
            } finally { reader.dispose(); }
        } catch (ApiException e) {
            throw e;
        } catch (Exception e) {
            throw new ApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "CORRUPT_IMAGE",
                    "El archivo tiene firma de imagen pero no se pudo leer (corrupto o truncado)");
        }
        if (w < cfg.minSide() || h < cfg.minSide()) {
            throw ApiException.badRequest("IMAGE_TOO_SMALL", "La imagen debe medir al menos " + cfg.minSide() + "x" + cfg.minSide() + " px");
        }
        if (w > cfg.maxWidth() || h > cfg.maxHeight()) {
            throw new ApiException(HttpStatus.UNPROCESSABLE_ENTITY, "IMAGE_DIMENSIONS_EXCEEDED",
                    "La imagen mide " + w + "x" + h + " px; el máximo es " + cfg.maxWidth() + "x" + cfg.maxHeight() + " px",
                    List.of(w, h));
        }
        return new ImageInfo(mime, ext, w, h, data.length);
    }

    static boolean isPng(byte[] d) {
        return d.length > 8 && (d[0] & 0xFF) == 0x89 && d[1] == 'P' && d[2] == 'N' && d[3] == 'G'
                && d[4] == 0x0D && d[5] == 0x0A && d[6] == 0x1A && d[7] == 0x0A;
    }

    static boolean isJpeg(byte[] d) {
        return d.length > 3 && (d[0] & 0xFF) == 0xFF && (d[1] & 0xFF) == 0xD8 && (d[2] & 0xFF) == 0xFF;
    }
}
