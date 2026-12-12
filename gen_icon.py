from PIL import Image, ImageDraw, ImageFilter
import os

SIZE = 512  # source size

def lerp(a, b, t):
    return int(a + (b - a) * t)

def lerp_color(c1, c2, t):
    return (lerp(c1[0], c2[0], t), lerp(c1[1], c2[1], t), lerp(c1[2], c2[2], t))

def draw_gradient_bubble(img, cx, cy, r, base):
    """Draw a glossy circle with radial gradient (light center -> dark edge)."""
    light = tuple(min(255, c + 70) for c in base)
    dark = tuple(max(0, c - 40) for c in base)
    draw = ImageDraw.Draw(img)
    # Concentric circles edge -> centre for smooth gradient
    for i in range(r, 0, -1):
        t = 1.0 - (i / r)  # 0 at edge, 1 at center
        if t > 0.5:
            c = lerp_color(base, light, (t - 0.5) * 2)
        else:
            c = lerp_color(dark, base, t * 2)
        draw.ellipse([cx - i, cy - i, cx + i, cy + i], fill=c + (255,))

    # Specular highlight: blurred white dot top-left
    hl_r = max(2, int(r * 0.22))
    hl_x = cx - int(r * 0.32)
    hl_y = cy - int(r * 0.32)
    hl_layer = Image.new('RGBA', img.size, (0, 0, 0, 0))
    hd = ImageDraw.Draw(hl_layer)
    hd.ellipse([hl_x - hl_r, hl_y - hl_r, hl_x + hl_r, hl_y + hl_r],
               fill=(255, 255, 255, 130))
    blur_r = max(1, int(r * 0.06))
    hl_layer = hl_layer.filter(ImageFilter.GaussianBlur(radius=blur_r))
    img.alpha_composite(hl_layer)

    # Tiny bright core in the highlight
    core_r = max(1, int(r * 0.08))
    cd = ImageDraw.Draw(img)
    cd.ellipse([hl_x - core_r, hl_y - core_r, hl_x + core_r, hl_y + core_r],
               fill=(255, 255, 255, 180))

def create_icon(size):
    img = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    # Dark background gradient: top #1A1A2E -> bottom #0F0F1E
    for y in range(size):
        t = y / size
        c = lerp_color((26, 26, 46), (15, 15, 30), t)
        draw.line([(0, y), (size, y)], fill=c + (255,))

    r = max(2, int(size * 0.3))
    # Left bubble (blue, upper-left)
    draw_gradient_bubble(img, int(size * 0.37), int(size * 0.42), r, (76, 139, 245))
    # Right bubble (purple, lower-right, overlapping)
    draw_gradient_bubble(img, int(size * 0.63), int(size * 0.58), r, (156, 108, 245))
    return img

# Generate all Android mipmap sizes
res_dir = r'C:/Users/wuyin/WorkBuddy/2026-12-12-13-46-43/bubble_chat_proto/android/app/src/main/res'
sizes = {
    'mipmap-mdpi':    48,
    'mipmap-hdpi':    72,
    'mipmap-xhdpi':   96,
    'mipmap-xxhdpi':  144,
    'mipmap-xxxhdpi': 192,
}

# Generate high-quality source first, then downscale
src = create_icon(SIZE)
print(f'Source icon: {SIZE}x{SIZE}')

for folder, sz in sizes.items():
    icon = src.resize((sz, sz), Image.LANCZOS)
    path = os.path.join(res_dir, folder, 'ic_launcher.png')
    icon.save(path, 'PNG')
    print(f'  {folder}/ic_launcher.png  {sz}x{sz}')

# Also save a preview
preview_path = os.path.join(res_dir, 'ic_launcher_preview.png')
src.save(preview_path, 'PNG')
print(f'Preview saved: {preview_path}')
print('Done!')
