"""Makes the two map styles of the Android app: the colors of the iPhone map, on OpenFreeMap tiles.

Input: tools/openfreemap-liberty.json (the OpenFreeMap "liberty" style, BSD license).
Output: app/src/main/assets/map-light.json and map-dark.json.
Run: python3 tools/make_map_style.py
"""
import copy, json, os

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = json.load(open(os.path.join(HERE, "openfreemap-liberty.json")))

LIGHT = dict(
    land="#F8F7F2", land2="#F1EFE8", water="#96D2F2", park="#B5E4A7", green="#C4E9B8", sand="#F5EFD2",
    minor="#FFFFFF", major="#D7D8DC", highway="#F3DCA4", casing="#E4E2DC", major_casing="#C3C4C9", path="#ECE9E1",
    rail="#CFCFD4", building="#EFEDE6", building_line="#E2DFD6", boundary="#B8B8BE",
    street_text="#77777D", place_text="#1C1C1E", poi_text="#6B6B70", water_text="#4E93C9", halo="#FFFFFF",
    poi_food="#E8772E", poi_shop="#D99A00", poi_lodging="#8A56D8", poi_park="#2F9E44", poi_transit="#2F6FDE",
    poi_culture="#D43F7A", poi_health="#E0453A",
)
DARK = dict(
    land="#232326", land2="#28282B", water="#16324A", park="#1F3A2A", green="#22382B", sand="#3A3728",
    minor="#3B3B3F", major="#4C4C51", highway="#5E5338", casing="#1A1A1C", major_casing="#1A1A1C", path="#2E2E31",
    rail="#3A3A3E", building="#2B2B2F", building_line="#333337", boundary="#5A5A60",
    street_text="#8E8E93", place_text="#E5E5EA", poi_text="#8E8E93", water_text="#5C8DB5", halo="#1C1C1E",
    poi_food="#F0914E", poi_shop="#E3B341", poi_lodging="#A681E8", poi_park="#55B866", poi_transit="#5B93F0",
    poi_culture="#E66A9B", poi_health="#EE6A60",
)
DROP = {"natural_earth", "building-3d", "road_area_pattern", "road_one_way_arrow", "road_one_way_arrow_opposite",
        "landcover_wetland"}

def restyle(c):
    style = copy.deepcopy(BASE)
    style["sources"].pop("ne2_shaded", None)
    layers = []
    for layer in style["layers"]:
        i, kind = layer["id"], layer["type"]
        if i in DROP:
            continue
        paint = layer.setdefault("paint", {})
        layout = layer.setdefault("layout", {})
        if kind == "background":
            paint["background-color"] = c["land"]
        elif kind == "fill":
            paint.pop("fill-pattern", None)
            paint.pop("fill-outline-color", None)
            if i == "park": color = c["park"]
            elif i.startswith("landcover_wood") or i.startswith("landcover_grass"): color = c["green"]
            elif i in ("landuse_pitch", "landuse_track", "landuse_cemetery"): color = c["green"]
            elif i == "water": color = c["water"]
            elif i == "landcover_sand": color = c["sand"]
            elif i == "landcover_ice": color = c["land2"]
            elif i == "building":
                color = c["building"]; paint["fill-outline-color"] = c["building_line"]
            elif i == "landuse_residential": color = c["land"]
            else: color = c["land2"]
            paint["fill-color"] = color
        elif kind == "line":
            if i.startswith("waterway"): color = c["water"]
            elif i == "park_outline": color = c["park"]
            elif i.startswith("boundary"): color = c["boundary"]
            elif i.startswith("aeroway"): color = c["land2"]
            elif "rail" in i: color = c["rail"]
            elif i.endswith("_casing"):
                color = c["major_casing"] if any(k in i for k in ("motorway", "trunk", "secondary", "link")) else c["casing"]
            elif "path_pedestrian" in i: color = c["path"]
            elif "motorway" in i: color = c["highway"]
            elif any(k in i for k in ("trunk_primary", "secondary_tertiary", "link")): color = c["major"]
            else: color = c["minor"]
            paint["line-color"] = color
        elif kind == "symbol":
            if i.startswith("water"): text = c["water_text"]
            elif i.startswith("highway-name"):
                text = c["street_text"]; layout["text-transform"] = "uppercase"; layout["text-letter-spacing"] = 0.08
            elif i.startswith("label_"): text = c["place_text"]
            elif i == "poi_transit":
                # The iPhone map shows no bus stops at city zoom.
                text = c["poi_transit"]; layer["minzoom"] = 16.5
            elif i.startswith("poi"):
                # Place names have a color for each kind of place, as on the iPhone map.
                text = ["match", ["get", "class"],
                        ["restaurant", "fast_food", "cafe", "bar", "beer", "food_court", "ice_cream", "bakery"], c["poi_food"],
                        ["shop", "grocery", "clothing_store", "department_store", "mall", "bank", "alcohol_shop"], c["poi_shop"],
                        ["lodging", "hotel"], c["poi_lodging"],
                        ["park", "garden", "golf", "pitch", "playground", "zoo", "stadium"], c["poi_park"],
                        ["bus", "railway", "rail", "airport", "ferry_terminal", "harbor", "aerialway"], c["poi_transit"],
                        ["museum", "art_gallery", "theatre", "cinema", "attraction", "monument", "castle", "library"], c["poi_culture"],
                        ["hospital", "pharmacy", "doctors", "dentist"], c["poi_health"],
                        c["poi_text"]]
                layout["text-font"] = ["Noto Sans Regular"]
            else: text = c["poi_text"]
            if "text-field" in layout:
                paint["text-color"] = text
                paint["text-halo-color"] = c["halo"]
                paint["text-halo-width"] = 1.2
        layers.append(layer)
    style["layers"] = layers
    return style

out = os.path.join(HERE, "..", "app", "src", "main", "assets")
for name, colors in (("map-light", LIGHT), ("map-dark", DARK)):
    json.dump(restyle(colors), open(os.path.join(out, name + ".json"), "w"), separators=(",", ":"))
    print(name, "written")
