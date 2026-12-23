use image::{imageops::FilterType, ImageReader, Limits};
use std::{
    env,
    fs::File,
    io::{self, Cursor, Read, Write},
};

const MAX_BYTES: u64 = 32 << 20;
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

fn valid(w: u32, h: u32, q: u8) -> bool {
    (1..=2048).contains(&w) && (1..=2048).contains(&h) && (1..=100).contains(&q)
}

fn cover(input: Vec<u8>, w: u32, h: u32, quality: u8) -> Result<Vec<u8>> {
    if !valid(w, h, quality) || input.len() as u64 > MAX_BYTES {
        return Err("invalid resize parameters".into());
    }
    let mut reader = ImageReader::new(Cursor::new(input)).with_guessed_format()?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(32768);
    limits.max_image_height = Some(32768);
    limits.max_alloc = Some(128 << 20);
    reader.limits(limits);
    let decoder = reader.into_decoder()?;
    use image::ImageDecoder;
    let (width, height) = decoder.dimensions();
    if width == 0
        || height == 0
        || u64::from(width) * u64::from(height) > 24_000_000
        || decoder.total_bytes() > 96 << 20
    {
        return Err("source too large".into());
    }
    let cw = width.min((height * w / h).max(1));
    let ch = height.min((width * h / w).max(1));
    let mut page = image::DynamicImage::from_decoder(decoder)?;
    let crop = page.crop((width - cw) / 2, 0, cw, ch);
    drop(page);
    let pixels = crop.resize_exact(w, h, FilterType::Triangle).into_rgba8();
    let encoded = webp::Encoder::from_rgba(&pixels, w, h)
        .encode_simple(false, quality.into())
        .map_err(|_| "WebP encoding failed")?;
    Ok(encoded.to_vec())
}

fn main() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [path, width, height, quality] = args.as_slice() else {
        return Err("usage: rook-resize FILE WIDTH HEIGHT QUALITY".into());
    };
    let mut bytes = Vec::new();
    File::open(path)?
        .take(MAX_BYTES + 1)
        .read_to_end(&mut bytes)?;
    let result = cover(bytes, width.parse()?, height.parse()?, quality.parse()?)?;
    io::stdout().write_all(&result)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn crops_from_top_and_encodes_webp() {
        let image = image::RgbImage::from_fn(48, 192, |_, y| {
            if y < 80 {
                image::Rgb([255, 0, 0])
            } else {
                image::Rgb([0, 0, 255])
            }
        });
        let mut input = std::io::Cursor::new(Vec::new());
        image.write_to(&mut input, image::ImageFormat::Png).unwrap();
        let bytes = cover(input.into_inner(), 32, 48, 80).unwrap();
        assert_eq!(&bytes[8..12], b"WEBP");
        let result = image::load_from_memory(&bytes).unwrap().to_rgb8();
        assert_eq!(result.dimensions(), (32, 48));
        assert!(result.get_pixel(16, 24)[0] > 200);
    }
    #[test]
    fn refuses_invalid_input_and_parameters() {
        assert!(cover(vec![0; 128], 320, 480, 80).is_err());
        for (w, h, q) in [(0, 1, 80), (1, 0, 80), (2049, 1, 80), (1, 1, 101)] {
            assert!(!valid(w, h, q));
        }
    }
}
