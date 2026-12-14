// SISTCAP Bus Safety Enclosure — Clean Minimal Lid (Buzzer Holes Only, No Decorative Cutouts, 0 Supports)
include <sistcap_case_params.scad>

module rounded_prism(l, w, h, r) {
  hull() {
    for (x = [r, l - r], y = [r, w - r]) {
      translate([x, y, 0]) cylinder(r = r, h = h);
    }
  }
}

module sistcap_case_clean_lid(for_print = true) {
  module lid_body() {
    difference() {
      union() {
        // Completely solid curved-corner top lid (1.2 mm thick)
        translate([0, 0, BASE_H])
          rounded_prism(BOX_L, BOX_W, LID_T, CORNER_R);

        // Underside curved slip-fit inner alignment lip (3.0 mm deep)
        translate([WALL_T + FIT_CLEAR, WALL_T + FIT_CLEAR, BASE_H - 3.0])
          difference() {
            rounded_prism(INNER_L - 2 * FIT_CLEAR, INNER_W - 2 * FIT_CLEAR, 3.0, CORNER_R - WALL_T - FIT_CLEAR);
            translate([1.4, 1.4, -0.5])
              rounded_prism(INNER_L - 2 * FIT_CLEAR - 2.8, INNER_W - 2 * FIT_CLEAR - 2.8, 4.0, max(1.0, CORNER_R - WALL_T - FIT_CLEAR - 1.4));
          }

        // 4 subtle friction press-nubs so lid stays snug upside-down yet lifts off by hand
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

      // 21-hole rounded 5x5 acoustic grille for Piezo Buzzer ONLY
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

sistcap_case_clean_lid(for_print = true);
