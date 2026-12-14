// SISTCAP Bus Safety Enclosure — PLAN B Open-Window Frame Lid (for ₹20 Clear Acrylic/OHP Sheet)
include <sistcap_case_params.scad>

module rounded_prism(l, w, h, r) {
  hull() {
    for (x = [r, l - r], y = [r, w - r]) {
      translate([x, y, 0]) cylinder(r = r, h = h);
    }
  }
}

module sistcap_case_lid(for_print = true) {
  module lid_body() {
    difference() {
      union() {
        // Curved-corner outer lid bezel frame
        translate([0, 0, BASE_H])
          rounded_prism(BOX_L, BOX_W, LID_T, CORNER_R);

        // Underside curved slip-fit inner alignment lip (3.0 mm deep for snug non-rattle fit)
        translate([WALL_T + FIT_CLEAR, WALL_T + FIT_CLEAR, BASE_H - 3.0])
          difference() {
            rounded_prism(INNER_L - 2 * FIT_CLEAR, INNER_W - 2 * FIT_CLEAR, 3.0, CORNER_R - WALL_T - FIT_CLEAR);
            translate([1.4, 1.4, -0.5])
              rounded_prism(INNER_L - 2 * FIT_CLEAR - 2.8, INNER_W - 2 * FIT_CLEAR - 2.8, 4.0, max(1.0, CORNER_R - WALL_T - FIT_CLEAR - 1.4));
          }

        // 4 subtle friction press-nubs on front & back lip edges so lid stays snug upside-down yet lifts off by hand
        for (nx = [50.0, 145.0]) {
          translate([nx, WALL_T - 0.04, BASE_H - 2.4])
            cube([12.0, 0.35, 1.4]);
          translate([nx, BOX_W - WALL_T - 0.31, BASE_H - 2.4])
            cube([12.0, 0.35, 1.4]);
        }

        // Underside buzzer retaining collar
        translate([BUZ_CENTER_X, BUZ_CENTER_Y, BASE_H - 4.2])
          difference() {
            cylinder(d = 27.0, h = 4.2);
            translate([0, 0, -0.5])
              cylinder(d = 24.4, h = 5.2);
          }

        // Underside NEO-6M 25x25 mm ceramic patch antenna holder frame
        translate([2.6, 10.0, BASE_H - 4.0])
          difference() {
            cube([28.6, 28.6, 4.0]);
            translate([1.4, 1.4, -0.5])
              cube([25.8, 25.8, 5.0]);
          }
      }

      // Solid Top Lid with crisp Transit Bus Silhouette Cutouts (sides filled solid!)
      // 3 Passenger Windows + Tall Boarding Door + Speed Stripe + Sloped Windshield + Headlight
      translate([56.0, 48.0, BASE_H - 0.5]) cube([20.0, 24.0, LID_T + 1.0]);
      translate([82.0, 48.0, BASE_H - 0.5]) cube([22.0, 24.0, LID_T + 1.0]);
      translate([110.0, 48.0, BASE_H - 0.5]) cube([22.0, 24.0, LID_T + 1.0]);
      translate([137.0, 27.0, BASE_H - 0.5]) cube([10.0, 45.0, LID_T + 1.0]);
      translate([56.0, 38.0, BASE_H - 0.5]) cube([76.0, 5.0, LID_T + 1.0]);
      translate([0, 0, BASE_H - 0.5])
        linear_extrude(height = LID_T + 1.0)
          polygon(points = [[153.0, 44.0], [181.5, 44.0], [168.5, 72.0], [153.0, 72.0]]);
      translate([182.0, 25.0, BASE_H - 0.5]) cube([6.0, 6.0, LID_T + 1.0]);

      // 2 C-Shaped Bus Wheel Arch Slots + Center Wheel Hubs (keeps surrounding lid solid!)
      for (wx = [84.0, 166.0]) {
        translate([wx, 21.0, BASE_H - 0.5])
          cylinder(r = 4.6, h = LID_T + 1.0);
        translate([0, 0, BASE_H - 0.5])
          linear_extrude(height = LID_T + 1.0)
            polygon(points = concat(
              [for (k = [0:16]) [wx + 14.4 * cos((195 - k * 210 / 16)), 21.0 + 14.4 * sin((195 - k * 210 / 16))]],
              [for (k = [0:16]) [wx + 11.0 * cos((-15 + k * 210 / 16)), 21.0 + 11.0 * sin((-15 + k * 210 / 16))]]
            ));
      }

      // 21-hole rounded 5x5 acoustic grille for Piezo Buzzer (Top Lid)
      for (row = [-2 : 2]) {
        for (col = [-2 : 2]) {
          if (abs(row) + abs(col) <= 3) {
            hx = BUZ_CENTER_X + col * BUZ_PITCH;
            hy = BUZ_CENTER_Y + row * BUZ_PITCH;
            translate([hx, hy, BASE_H - 1.0])
              cylinder(d = BUZ_HOLE_D, h = LID_T + 2.0);
          }
        }
      }
    }
  }

  if (for_print) {
    // Flip top-face down onto Z = 0 print bed so zero supports are needed
    translate([0, BOX_W, BASE_H + LID_T])
      rotate([180, 0, 0])
        lid_body();
  } else {
    lid_body();
  }
}

sistcap_case_lid(for_print = true);
