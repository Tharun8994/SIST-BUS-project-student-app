// SISTCAP Bus Safety Hardware Enclosure — PLAN B: Ultra-Light Hybrid Frame (mm)
// 3D-printed curved skeleton frame + open top window for cheap ₹20 clear acrylic/plastic sheet

$fn = 48;

// Slim Low-Cost Closed-Lid Shell & Tolerances
WALL_T       = 1.4;                          // Slim sturdy perimeter walls
FLOOR_T      = 1.2;                          // Light 6-layer floor
LID_T        = 1.2;                          // Closed 6-layer slim removable lid
CORNER_R     = 6.0;                          // Smooth curved outer corners
FIT_CLEAR    = 0.22;                         // Snug press-fit wall clearance (plus 4 friction nubs)

// Breadboard Exact Spec (175 x 67 x 8 mm)
BB_LEN       = 175.0;
BB_WID       = 67.0;
BB_THK       = 8.0;
BB_MARGIN    = 1.4;
BB_BAY_L     = BB_LEN + BB_MARGIN;           // 176.4 mm
BB_BAY_W     = BB_WID + BB_MARGIN;           // 68.4 mm

// Compact Sensor & End Module Corridors
FRONT_BAY_W  = 21.6;
LEFT_BAY_L   = 26.6;

// Overall Box Outer Dimensions (Base)
INNER_L      = LEFT_BAY_L + BB_BAY_L + 1.2;  // 204.2 mm
INNER_W      = FRONT_BAY_W + BB_BAY_W + 1.2; // 91.2 mm
INNER_H      = 44.0;                         // 36.0 mm headroom strictly above 8 mm breadboard

BOX_L        = INNER_L + 2 * WALL_T;         // 207.0 mm
BOX_W        = INNER_W + 2 * WALL_T;         // 94.0 mm
BASE_H       = FLOOR_T + INNER_H;            // 45.2 mm

// Breadboard Coordinate Window inside Base (right-aligned for USB-C port)
BB_X0        = BOX_L - WALL_T - 0.4 - BB_BAY_L; // 28.8 mm .. 205.2 mm
BB_Y0        = BOX_W - WALL_T - 0.6 - BB_BAY_W; // 23.6 mm .. 92.0 mm
BB_Y_CENTER  = BB_Y0 + BB_BAY_W / 2;            // 57.8 mm

// 1. Left-Wall HC-SR04 Ultrasonic Sensor "Eyes" (X = 0..WALL_T)
US_EYE_D     = 16.6;
US_EYE_PITCH = 26.0;
US_CENTER_Y  = BOX_W / 2;                    // 47.0 mm
US_CENTER_Z  = 27.0;

// 2. Right-Wall Rectangular USB-C Port Cutout (X = BOX_L-WALL_T..BOX_L, opposite HC-SR04)
USB_RECT_W   = 18.0;
USB_RECT_H   = 13.0;
USB_CENTER_Y = BB_Y_CENTER;                  // 57.8 mm
USB_CENTER_Z = 19.5;

// 3. Front-Wall ESP32-CAM Lens Facing Hole (centered in middle of Front Wall)
CAM_HOLE_D   = 12.4;
CAM_CENTER_X = BOX_L / 2;                    // 103.5 mm
CAM_CENTER_Z = 26.5;

// 4. Top Lid Buzzer Sound Grille (Left-Rear corner bay behind HC-SR04)
BUZ_CENTER_X = 17.5;
BUZ_CENTER_Y = 72.0;
BUZ_HOLE_D   = 2.2;
BUZ_PITCH    = 4.4;
