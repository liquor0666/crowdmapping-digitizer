# crowdmapping-digitizer
Browser-based collaborative GIS digitizer with Leaflet, grid locking, file upload to digitize and Supabase PostGIS backend.


# crowdmapping-digitizer

Browser-based collaborative GIS digitizer built with **Leaflet**, **Turf.js**, and a **Supabase PostGIS** backend. It supports multi-user grid generation and locking, file uploads for digitizing, team collaboration, and two-pass quality validation.

## Key Features

- **4-Corner Grid Generation & Simple Grid Names:** Generate row/column task grids across a 4-corner polygon on the map with clean sequential names (`Grid 1`, `Grid 2`, `Grid 3`, ...).
- **Grid Locking & Multi-Mapper Workflow:** Toggle **Grid Mode** to claim available (`available` / green) grid cells atomically, lock active cells (`locked` / red) to prevent collisions, release locks automatically when switching grids, and track who last worked on a cell.
- **Upload Files to Digitize:** Import `.geojson` / `.json` files (or paste GeoJSON) into an editable vector layer—and optionally stage features for active grid submission—so you can inspect, add, or refine features before submitting.
- **Cursor Modes & Drawing Tools:** Switch cleanly between **Pan**, **Draw** (Polygon, Line, Rectangle, Point with Finish / Undo / Cancel), and **Select** modes, plus load reference GeoJSON, XYZ tiles, WMS, or WFS layers.
- **Team Presence, Layer Sharing & Chat:** Join a Team ID to see active teammates, push layers or finished features across the team, and coordinate in real time via team chat.
- **PostGIS Storage & 2-Pass Consensus (`crowdmapsetup.sql`):** Stores grids (`task_grids`) and digitized features (`digitized_features`) in PostGIS with spatial GIST indexes, a `validated_master_layer` view, and two-pass Intersection over Union (IoU) agreement checks (`>= 80%` auto-validates; lower agreement flags for a tie-breaker pass).

## Project Structure

```text
crowdmapping-digitizer/
├── online_gis.html          # Standalone web GIS digitizing client
├── sql/
│   └── crowdmapsetup.sql    # PostGIS schema, views, locking/grid RPCs, and 2-pass submission logic
├── LICENSE
└── README.md
