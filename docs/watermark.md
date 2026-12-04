# Watermark

A text or a logo drawn on photos before they're uploaded, per destination,
as part of image processing (`imageProcessing` in destinations.json). Every
platform (Mac, desktop, mobile) does the same; this file is the spec they
follow.

## Setting

`imageProcessing.watermark`, absent when off:

```json
{
  "text": "© Mert",
  "logo": true,
  "position": "bottomRight",
  "opacity": 50,
  "scale": 20
}
```

- `text`: up to 100 characters, trimmed; absent or empty for none.
- `logo`: true when a logo image is set. The image itself is a PNG kept on
  the device (Mac: `~/Library/Application Support/Aktar/Watermarks/<destination id>.png`,
  desktop: the app's data folder, same name; mobile: the app's documents
  folder, same name). It's never uploaded or transferred.
- `position`: `topLeft`, `topRight`, `bottomLeft`, `bottomRight` (default)
  or `center`.
- `opacity`: 30, 50, 80 or 100 (percent). Default 50.
- `scale`: 10, 20 or 30: the watermark's width as a percent of the photo's
  width. Default 20.

A watermark with neither text nor a logo is off. When both are set the logo
is drawn and the text is not (one mark, not two). A logo whose file is gone
(another device, a removed file) falls back to the text, or to no mark; the
rest of the processing (format, compression, resize) still applies, and so
does it when the text can't be drawn.

Decoders are lenient: an unknown position is `bottomRight`, an opacity or
scale outside the options goes to the nearest option, anything else that
doesn't read leaves the watermark off (the rest of `imageProcessing` still
applies).

## Drawing

On the upright pixels, after a resize and before encoding:

- Width: `scale`% of the photo's width. A logo keeps its aspect ratio; its
  height is also capped at `scale`% of the photo's height. Text is drawn
  in the system's semibold sans serif at the size that makes it that wide,
  capped at 8% of the photo's height, white with a soft dark shadow (so it
  reads on light and dark photos).
- Margin from the edges: 3% of the photo's shorter side.
- Alpha: `opacity`.

Which files: the same as the rest of image processing (JPEG, PNG, HEIC,
WebP, TIFF, BMP; not GIF, SVG, animated PNG or WebP, or anything over the
size and pixel limits). A watermark makes a photo go through processing even
when the format and size are kept: it's re-encoded in its own format (lossy
formats at the chosen quality, else 90%), and the "only when smaller" check
is skipped.

Not watermarked: thumbnails (they're made from the original), files from a
file request (they're someone else's), and encrypted uploads' pages (the
file itself is, before it's encrypted).

## Form

Under Image Processing: **Watermark** Off / Text / Logo. Text: a text field.
Logo: Choose Image... (PNG or JPEG; stored as PNG, at most 1024 px on its
longest side), with a small preview and Remove. Then Position, Opacity, Size
(Small 10%, Medium 20%, Large 30%). Caption: "Drawn on photos before they're
uploaded. The original on this device stays as it is."

## Destination transfer

`watermark` travels inside `imageProcessing` with `logo` always left out (the
receiving device has no logo file): a logo-only watermark arrives off; text
and logo arrive as text only.
