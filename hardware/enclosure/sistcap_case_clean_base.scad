// SISTCAP Bus Safety Enclosure — Clean Minimal Base (Functional Component Holes ONLY, 0 Supports)
include <sistcap_case_params.scad>

module rounded_prism(l, w, h, r) {
  hull() {
    for (x = [r, l - r], y = [r, w - r]) {
      translate([x, y, 0]) cylinder(r = r, h = h);
    }
  }
}

module sistcap_case_clean_base() {
  difference() {
    // Solid curved-corner frame (6 mm corner radius, 1.4 mm walls, closed flat floor & closed back wall)
    rounded_prism(BOX_L, BOX_W, BASE_H, CORNER_R);

    // Curved-corner inner cavity
    translate([WALL_T, WALL_T, FLOOR_T])
      rounded_prism(INNER_L, INNER_W, INNER_H + 1.0, CORNER_R - WALL_T);

    // 1. Left-wall HC-SR04 dual circular "eyes" holes
    for (dy = [-US_EYE_PITCH / 2, US_EYE_PITCH / 2]) {
      translate([-1.0, US_CENTER_Y + dy, US_CENTER_Z])
        rotate([0, 90, 0])
          cylinder(d = US_EYE_D, h = WALL_T + 2.0);
    }

    // 2. Right-wall RECTANGULAR USB-C hole (opposite left eyes)
    translate([BOX_L - WALL_T - 1.0, USB_CENTER_Y - USB_RECT_W / 2, USB_CENTER_Z - USB_RECT_H / 2])
      cube([WALL_T + 2.0, USB_RECT_W, USB_RECT_H]);

    // 3. Front-wall ESP32-CAM lens hole ONLY (centered, smooth flat wall everywhere else)
    translate([CAM_CENTER_X, -1.0, CAM_CENTER_Z])
      rotate([-90, 0, 0])
        cylinder(d = CAM_HOLE_D, h = WALL_T + 2.0);
  }

  // Internal breadboard & sensor cradles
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

sistcap_case_clean_base();
