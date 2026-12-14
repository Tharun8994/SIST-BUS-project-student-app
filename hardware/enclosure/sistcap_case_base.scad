// SISTCAP Bus Safety Enclosure — PLAN B Skeleton Frame Base (0 Supports)
include <sistcap_case_params.scad>

module rounded_prism(l, w, h, r) {
  hull() {
    for (x = [r, l - r], y = [r, w - r]) {
      translate([x, y, 0]) cylinder(r = r, h = h);
    }
  }
}

module sistcap_case_base() {
  difference() {
    // Curved-corner ultra-light frame (6 mm corner radius, 1.4 mm walls)
    rounded_prism(BOX_L, BOX_W, BASE_H, CORNER_R);

    // Curved-corner inner cavity
    translate([WALL_T, WALL_T, FLOOR_T])
      rounded_prism(INNER_L, INNER_W, INNER_H + 1.0, CORNER_R - WALL_T);

    // Cost-saver floor weight-relief windows beneath the 175 x 67 mm breadboard
    for (fx = [38.0, 94.0, 150.0]) {
      translate([fx, 10.0, -0.5])
        cube([48.0, 74.0, FLOOR_T + 1.0]);
    }

    // Back-wall middle GPS Location Pin + Telemetry Signal Waves (simple project-themed vents)
    translate([0, BOX_W + 0.5, 0])
      rotate([90, 0, 0])
        linear_extrude(height = WALL_T + 1.0) {
          // Center GPS teardrop pin
          polygon(points = concat(
            [[103.5, 11.5]],
            [for (k = [0:12]) [103.5 + 7.2 * cos(-15 + k * 210 / 12), 26.5 + 7.2 * sin(-15 + k * 210 / 12)]]
          ));
          // 3 Left & Right curved Wi-Fi / GPS signal waves
          for (ring = [[13.0, 16.5, 34], [20.2, 23.7, 30], [27.4, 30.9, 26]]) {
            for (dir = [-1, 1]) {
              polygon(points = concat(
                [for (k = [0:8]) [103.5 + dir * ring[1] * cos(-ring[2] + k * 2 * ring[2] / 8), 24.5 + ring[1] * sin(-ring[2] + k * 2 * ring[2] / 8)]],
                [for (k = [0:8]) [103.5 + dir * ring[0] * cos(ring[2] - k * 2 * ring[2] / 8), 24.5 + ring[0] * sin(ring[2] - k * 2 * ring[2] / 8)]]
              ));
            }
          }
          // Left & Right side Bus Tail-Light beacons + 3 stepped horizontal transit speed grille slots
          for (cx = [22.0, 185.0]) {
            translate([cx, 24.5]) circle(r = 3.8, $fn = 24);
          }
          for (bar = [[15.0, 22.0], [24.5, 27.0], [34.0, 32.0]]) {
            hull() {
              translate([33.5, bar[0]]) circle(r = 2.0, $fn = 16);
              translate([31.5 + bar[1] - 2.0, bar[0]]) circle(r = 2.0, $fn = 16);
            }
            hull() {
              translate([175.5 - bar[1] + 2.0, bar[0]]) circle(r = 2.0, $fn = 16);
              translate([173.5, bar[0]]) circle(r = 2.0, $fn = 16);
            }
          }
        }

    // 1. Left-wall HC-SR04 dual circular "eyes" holes
    for (dy = [-US_EYE_PITCH / 2, US_EYE_PITCH / 2]) {
      translate([-1.0, US_CENTER_Y + dy, US_CENTER_Z])
        rotate([0, 90, 0])
          cylinder(d = US_EYE_D, h = WALL_T + 2.0);
    }

    // 2. Right-wall RECTANGULAR USB-C hole (opposite left eyes)
    translate([BOX_L - WALL_T - 1.0, USB_CENTER_Y - USB_RECT_W / 2, USB_CENTER_Z - USB_RECT_H / 2])
      cube([WALL_T + 2.0, USB_RECT_W, USB_RECT_H]);

    // 3. Front-wall centered ESP32-CAM lens hole + symmetric Bus Headlights & Front Grille vents
    translate([CAM_CENTER_X, -1.0, CAM_CENTER_Z])
      rotate([-90, 0, 0])
        cylinder(d = CAM_HOLE_D, h = WALL_T + 2.0);
    translate([0, -0.5, 0])
      rotate([-90, 0, 0])
        linear_extrude(height = WALL_T + 1.0) {
          // Outer Bus Headlights
          for (cx = [24.0, 183.0]) {
            translate([cx, -16.0]) circle(r = 4.0, $fn = 24);
          }
          // Twin horizontal Bus Front Grille slots flanking ESP32-CAM PCB rails
          for (row = [[-31.0, 34.0], [-21.0, 28.0]]) {
            hull() {
              translate([41.9, row[0]]) circle(r = 1.9, $fn = 16);
              translate([40.0 + row[1] - 1.9, row[0]]) circle(r = 1.9, $fn = 16);
            }
            hull() {
              translate([167.0 - row[1] + 1.9, row[0]]) circle(r = 1.9, $fn = 16);
              translate([165.1, row[0]]) circle(r = 1.9, $fn = 16);
            }
          }
        }
  }

  // Minimal breadboard & sensor cradles
  translate([BB_X0, BB_Y0 - 1.4, FLOOR_T])
    cube([BB_BAY_L, 1.4, 5.0]);
  translate([BB_X0 - 1.4, BB_Y0 - 1.4, FLOOR_T])
    cube([1.4, BB_BAY_W + 1.4, 5.0]);

  // HC-SR04 PCB bottom cradle ledge
  translate([WALL_T, US_CENTER_Y - 23.0, FLOOR_T])
    cube([4.6, 46.0, US_CENTER_Z - 11.5 - FLOOR_T]);

  // ESP32-CAM vertical side guide rails centered behind Front Wall camera hole
  for (sx = [-15.2, 13.8]) {
    translate([CAM_CENTER_X + sx, WALL_T, FLOOR_T])
      cube([1.4, 5.5, 28.0]);
  }
}

sistcap_case_base();
