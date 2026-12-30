"""Closed relief tile sampled from overlapping, soft-edged shape footprints."""

import math


def _number(value, label, low, high):
    if type(value) not in (int, float) or not low <= value <= high:
        raise ValueError(f"{label} must be a number in [{low}, {high}]")
    return float(value)


def _footprint(shape):
    keys = {"kind", "x", "y", "rx", "ry", "height", "softness"}
    if not isinstance(shape, dict) or set(shape) - keys:
        raise ValueError(f"Expected shape object with keys from {sorted(keys)}")
    kind = shape.get("kind")
    if kind not in ("ellipse", "box", "diamond"):
        raise ValueError("kind must be ellipse, box or diamond")
    x = _number(shape.get("x", 0), "x", -1, 1)
    y = _number(shape.get("y", 0), "y", -1, 1)
    rx = _number(shape.get("rx"), "rx", .01, 2)
    ry = _number(shape.get("ry"), "ry", .01, 2)
    height = _number(shape.get("height"), "height", 0, 1)
    softness = _number(shape.get("softness", .4), "softness", .01, 1)

    def sample(u, v):
        a, b = abs(u - x) / rx, abs(v - y) / ry
        if kind == "ellipse":
            distance = math.sqrt(a * a + b * b)
        elif kind == "box":
            distance = max(a, b)
        else:
            distance = a + b
        t = min(1., max(0., (1 - distance) / softness))
        return height * t * t * (3 - 2 * t)

    return sample


def relief_mesh(shapes, cells=96, thickness=.12):
    """Return vertices and outward faces. Shared perimeter seals the sides."""
    if type(cells) is not int or not 4 <= cells <= 256:
        raise ValueError("cells must be an integer in [4, 256]")
    if not isinstance(shapes, list) or not 1 <= len(shapes) <= 32:
        raise ValueError("Expected 1 to 32 shapes")
    thickness = _number(thickness, "thickness", .01, 1)
    samples = [_footprint(shape) for shape in shapes]
    stride = cells + 1
    axis = [2 * i / cells - 1 for i in range(stride)]
    vertices = [(x, y, max(sample(x, y) for sample in samples)) for y in axis for x in axis]
    faces = []
    for row in range(cells):
        for col in range(cells):
            i = row * stride + col
            faces.append((i, i + 1, i + stride + 1, i + stride))

    rim = []
    for start, step in ((0, 1), (cells, stride), (stride**2 - 1, -1), (cells * stride, -stride)):
        rim.extend(start + i * step for i in range(cells))
    bottom = len(vertices)
    vertices.extend((*vertices[i][:2], -thickness) for i in rim)
    for i, top in enumerate(rim):
        j = (i + 1) % len(rim)
        faces.append((top, bottom + i, bottom + j, rim[j]))
    faces.append(tuple(reversed(range(bottom, len(vertices)))))
    return vertices, faces


def icon_sheet(icons, cells=48):
    """Pack up to 64 reliefs in a square orthographic view, row-major from top left."""
    if not isinstance(icons, list) or not 1 <= len(icons) <= 64:
        raise ValueError("Expected 1 to 64 icons")
    if type(cells) is not int or not 4 <= cells <= 128 or cells**2 * len(icons) > 262144:
        raise ValueError("Expected 4..128 cells and at most 262144 total surface quads")
    side = math.ceil(math.sqrt(len(icons)))
    center = (side - 1) / 2
    vertices, faces = [], []
    for index, shapes in enumerate(icons):
        tile, polygons = relief_mesh(shapes, cells)
        dx = (index % side - center) * 2.5
        dy = (center - index // side) * 2.5
        offset = len(vertices)
        vertices.extend((x + dx, y + dy, z) for x, y, z in tile)
        faces.extend(tuple(offset + i for i in face) for face in polygons)
    return vertices, faces, side * 2.5
