# Apex Ink · forest rally

Pick any of six cars with the arrows, A and D, keys 1 to 6, the D-pad or
a tap on its name. C cycles through three exterior views, a camera facing
the driver, a view over the shoulder and a dash camera looking back.
Press **X** or D-pad up to cycle through 2 Laps, Duel and Descent.
You can also tap the event name. Start with Enter, Space, the accelerator
or the yellow button. V lets you watch a demonstration. G or D-pad down
returns to the garage and ends the current race.

**Drift Cup** starts with six competition builds tuned for close racing.
Press **B** in the garage, tap the class switch, or press Back on a
controller to choose **Factory**. Factory keeps the original engine
outputs and gearing. The first car across the line wins in Factory.
In Drift Cup the lowest race time after drift credit wins. The position
shown while driving is your place on the road. Each class keeps separate
best laps for each car during the session.

## One-on-one duel

Choose **Duel** in the upper right of the garage. You start 5.2 metres
behind the Trueno on the last 1.30 km of
the circuit. Pick the Trueno to chase the BMW 325i instead. Both classes
are available. The orange section on the map shows the next 120 metres
and a chequered flag marks the finish.

Each car trips a timing beam every 10 metres. The split shows how far
ahead or behind you were at the last beam you both passed. The position
number still tracks the order on the road. Drift Cup subtracts the
credit each driver had banked by the beam. A late catch can turn a
second place on the road into a win. Factory compares elapsed times.
Reversing or recovering cannot overwrite a split.

G returns to the garage with the same event selected. Drift School
temporarily sets the duel aside. Choose **2 Laps** to race the full field.
Your fastest duel times are kept separately from best laps for each
class and car during the session.

## North Pass descent

Select **Descent** or press **X** twice from 2 Laps. A standing start
on the crest leads into five bends and a 42 metre drop over one kilometre.
Three pairs of yellow clock boards divide the road into four equal sectors.
The number of diagonal stripes identifies each sector boundary.

Your first complete run sets a target for this car and class. On a
retry the green dot and the translucent car follow your actual line at
the same elapsed time. Watch the rear lamps for your braking points.
The split compares your times at the last 10 metre beam you crossed.
You can trail the car and lead on Cup time if you have banked enough
drift credit. A spin costs the unbanked part of your current slide.
In Factory the clock shows elapsed time.

Press **B** or tap **Ghost** to hide or show the car. Use D-pad right
during a run or the left face button during a replay. The map keeps
its marker. **H** hides the race overlay and the car together. Photo
mode leaves the ghost out of the picture.

The [recorder](ghost.sq) samples position, velocity, suspension, steering
and wheel rotation up to 30 times a second. It keeps whole revolutions
so a spinning wheel can turn more than half a turn between samples.
Position and heading follow cubic curves between samples. A recovery
cuts directly to the new position. After 3,072 samples the recorder
halves the sample rate to keep space for the finish. The ghost fades
when you overlap and uses a separate depth buffer. It cannot collide,
throw spray, cast light or affect your score.

Press **C** at the finish or choose **Times** to see your splits and
compare them with your previous best. Cup shows cumulative road time,
credit and Cup time. Factory shows individual sector times and total
elapsed time. **V** replays the original comparison even if you just
beat it. **Enter** goes back to the start. Best runs stay in memory
for the current session, separately for all six cars and both classes.

The [trip counter](gauges.sq) starts at zero on every grid, including
the shorter events and rolling starts. It measures the average rotation
of the driven wheels at the nominal rolling radius. Wheelspin advances
the counter. Locking both driven wheels stops it. A recovery keeps the
reading. Timing beams always use distance along the course.

## Drift School

Press **F** in the garage, tap **Drift School** or **Drill**, or press
the east face button (B on Xbox). Use left and right, 1–3 or a route
diagram to choose a run. Enter, Space or the accelerator puts you on
the road at speed. Each run uses the selected car's Cup setup. G or
D-pad down takes you back to your previous class. R, Retry or Back
on a controller restarts the exercise immediately.

| Run        |   Start | Distance | Bends to catch           | Gold credit |
| ---------- | ------: | -------: | ------------------------ | ----------: |
| Sweeper    | 90 km/h |    145 m | Right                    |      0.55 s |
| Switchback | 72 km/h |    245 m | Right, left              |      0.75 s |
| Hairpin    | 90 km/h |    415 m | Right, left, tight right |      1.25 s |

Press **B** on a lesson card, use **D-pad up** or tap **Entry** to
cycle through **Open**, **Footwork**, **Tandem** and **Clipping**. In the first two
you drive solo for time credit. In Footwork, qualify the first
entry with the technique for your car and keep the handbrake off for
the whole run. V shows how to do it with that car on that course.

In **Open**, try a handbrake entry. Turn in as you approach the paired
amber boards. Tap Space or Slide for about a third of a second and
release. As the rear steps out, point
the front wheels back towards the direction of travel. On the first
right, this means steering left. Aim for 17–30 degrees in the green
band and unwind as the car straightens. Get straight before the
chequered boards to bank the last slide.

**Footwork, rear drive** (Trueno, BMW, Escort) requires a clutch kick.
The engine must spin up above the driven wheels under power and
deliver torque as the clutch takes up. For the Trueno, try the Sweeper
in third. Brake on the approach to about 75 km/h. As you turn in,
apply the gas, hold Shift for about a third of a second and release.
Watch the blue bar fall as the clutch takes the load. The trip computer
shows slip angle, the four controls and the time you stand to earn.
Pending time becomes banked time when you catch the slide.

**Footwork, front drive** (Golf, 205, Trabant) requires a pendulum turn.
Steer briefly to the left as you approach the first right. Turn back
to the right as you lift or trail the brakes. The judge checks your
steering input, the front wheels and the car’s rotation in both
directions. Catch the slide and feed in the throttle to pull the car
out of the corner.

With the assists off a shorter handbrake tap is often enough in Open.
In a rear-drive car, ease off if the tail keeps coming round.
The steering keys have extra opposite lock during unaided slides.
H hides the angle scale and coach along with the rest of the overlay.

**Tandem** starts you a few metres behind a Trueno, or a BMW 325i if
you chose the Toyota. Follow it through the same bends. You can use
either pedal technique or a handbrake entry. Give the leader room to
rotate. Aim for a gap of two to four metres, match the path and angle
of its slide and catch your own. The lead car takes the same rolling
start a fraction earlier and uses the same Cup physics and controls.

The [tandem judge](tandem.sq) samples the lead car's offset from the
centre of the road and its slip angle every half metre. It compares
your drift at the same place on the road. Only new ground covered in
a scoring slide counts. The closer the match, the more of each metre
you earn. Inside four metres there is no extra reward for closing in.
The gap is measured along the course, less half of each car's length.
The trip computer and HUD show metres in this mode. The amber part of
the meter turns green when you bank a catch.

| Run        | Silver | Gold |
| ---------- | -----: | ---: |
| Sweeper    |   10 m | 18 m |
| Switchback |   16 m | 25 m |
| Hairpin    |   26 m | 40 m |

For any medal, catch at least **3 matched metres on each bend** and
finish within 14 m of the leader. A pass, impact, spin or taking the
centre of your car off the road ends the chase. Silver and gold also
need the total shown above. To race for the finish instead, use **X**
in the garage to choose **Duel**.

**Clipping** puts two flexible posts in each bend. Bring the nose past
the amber post with one white band on the inside. Keep sliding and
swing the tail past the blue post with two bands on the outside. Stay
between them, within 1.20 m of each. Countersteer and catch the slide
to bank the pair. A spin, contact or leaving the gravel ends the attempt.
You can keep practising or press R for another run.

The [judge](clipping.sq) measures the shortest gap from the car's
bevelled body to the edge of each 15 cm radius foot, including the
motion between frames. The closest part must be at least half a metre
ahead of the body centre for amber, or behind it for blue, during a
scoring slide in the direction of the turn. Watch the two distances in
centimetres. Each post is worth up to 100 points, losing one point per
1.2 cm of clearance, rounded to the nearest point with a minimum of one.
For example, 12 cm at the nose and 36 cm at the tail earn 160 points.
Bronze needs every pair. Silver and gold also require the following totals.

| Run        | Silver | Gold | Maximum |
| ---------- | -----: | ---: | ------: |
| Sweeper    |     70 |  110 |     200 |
| Switchback |    140 |  220 |     400 |
| Hairpin    |    210 |  330 |     600 |

Press V, tap Watch or click the left stick on the lesson card to watch
a gold run in the selected car. Space, the lower face button or ½×
switches between half and full speed. Watch the wheel and pedals at the
bottom of the picture and the cues above the road. C changes camera,
R restarts the example and V takes you back to the card. Press Enter or
tap My turn to retry from the same start with your own shift and assist
settings. The example runs the ordinary driving physics with a stick,
automatic gears and assists. It cannot change a medal or set a record.

The [instructor](entries.sq) has individual braking, steering and pedal
targets for each car and bend. The [school](school.sq) uses the race's
drift judge and timing beam. In Open and Footwork, bronze requires
a catch on each marked bend and, in Footwork, the specified entry.
For silver, stay on the gravel without hitting anything and save at
least 0.25 s on the Sweeper, or link a pair of opposite turns on the
other two runs. Gold adds the time credit target in the first table.

Each car keeps separate Open, Footwork, Tandem and Clipping medals per run for
the session. More credit breaks a tie, then the quicker finish. Press V
on the results card to replay the run
with the same cameras, controls and steering display as a race.

## Racing and replays

In **2 Laps** you start sixth on a 4.076 km forest road.
Drive with WASD, arrows, the touch pads or a controller. Tap or hold an arrow on a touch screen.
Slide across to the other arrow to unwind and countersteer in one movement.
The gap is straight ahead. Slide between Brake and Gas to feather the pedals
or coast in the middle. Both thumbs work independently with Slide or Clutch held.
You can set the steering on the grid while the clutch is open.
Space locks the rear wheels. C cycles between
the cockpit and two chase distances. In the cockpit press **I** or
flick the right stick right to show the windscreen frame, inner rubber
and roof lining. Tap the top centre of the driving view for the same
switch. The setting lasts until you close the game.

Hold **L** in the cockpit to check the driver's door mirror. In a live
run you can also hold the left stick button or touch and hold either
outer edge of the windscreen, level with the road. The view turns right
on the Trueno and left on the other cars. Release to look ahead again.
You can use **L** while watching a replay without changing the recording.

R recovers you on the road. H hides the overlay. P pauses. N or D-pad up toggles the co-driver. The clocks, trip computer and
start lamps stay on. In the full race the orange line shows the next 180 m.
The red and green bars under the rev counter show brake and throttle
travel. A blue bar follows your clutch pedal. An amber (!) shows a
handbrake application. The foot brake
operates the rear stop lamps independently. Keep braking to a stop
and hold to select reverse. The white lamp comes on as **R** engages.
Lift to coast in R. Hold the accelerator to brake, come to rest and
pull away in first. Hold the clutch with the brake to stay in first.
Rolling downhill backwards in a forward gear leaves the white lamp off.

At the finish, press **C**, tap **Times** or use the upper face button
to compare the drivers. The amber row is yours. Drift Cup shows road
position and time alongside the number of drifts, credit and final time.
Factory shows the gap to the winner. Cars still driving have no time
until they reach the line. Press C again to see your result.

Click Replay, press V or click the left stick to watch
your race. Press C to switch between the trackside broadcast, the
driver's seat, two chase distances, DRIVER, SHOULDER and DASH CAM. Space, the lower
face button or ½× toggles half speed. It stays on through a camera change,
jump or restart. H hides the strip, R restarts the replay and V returns
to the results. The touch pad has the same controls.
You can still pause the game while watching. Use left and right on the
keyboard, D-pad or touch pad to jump between highlights. Each jump starts
a few seconds before turn-in, a pass or a line crossing. Amber dots mark
new positions held for at least a second. White ticks mark lap endings.
Green flags mark the drift that saved the most time in each quarter of
each lap. Tap a flag to watch the entry through the exit, or tap anywhere
on the bar to seek. Unbanked slides leave no flag.

The dashboard scales with the size of the game on the page. On narrow
screens the replay clocks move above the bar, leaving room for the
steering and pedal gauges. A tap just below the bar selects the closest
flag within 11 CSS pixels in this layout. In the cockpit the lesson
and drift credit sit to the driver's side of the rear-view mirror.

The [trackside cameras](broadcast.sq) check the approach, racing line
and exit against trees, banks and railings before choosing a verge. Each
camera pans from a fixed point. The lens opens to fit the car as it
slides past, including on a phone in portrait orientation. The two
moving shots pick a side at the cut, rise above a passing rival and
stay inside the guardrails. Another car can still pass in front of a
stationary camera.

The three passenger cameras are bolted to the car and switch sides
with the driver. DRIVER shows the steering and gear changes. SHOULDER
looks past the helmet and out onto the road. DASH CAM looks back from
the foot of the windscreen, showing the driver's face, arms and wheel.
Its mount allows extra space for the 601's column shifter. All three
use the interior mix. A depth test keeps
the water behind the controls and the driver. The live instrument
texture, clock covers, shift lights and switches are shared between the
cockpit and the passenger views. The interior cameras leave the centre
of the garage view clear. H hides the remaining controls.

The replay wheel shows the actual steering wheel angle after assists.
It turns green during opposite lock. The number in the hub is the gear.
The four bars on the right show throttle, foot brake, handbrake and
clutch travel, including automatic launches and shifts.

During a replay press **T**, click the right stick or tap **Tyres** to
inspect each wheel. FL and FR are front left and front right, RL and RR
are behind them. The readings are tread temperature in °C, inflation
pressure in kPa and the temperature of the disc face or drum lining
surface in °C. Brake readings turn amber at 100 °C and red when braking
torque starts to fade. The white mark on a slip bar indicates peak force for
the current load and surface. The bar turns amber past that peak.
LOCK means the wheel has stopped turning while the contact is sliding.
AIR means the wheel has no load. Look for the rear wheels locking on
entry, then for the bars to shrink as the driver catches the slide.
T changes only the display during replay. It controls assists when driving.

[Race timing](timing.sq) starts on green. During the countdown the replay
shows GRID. The clocks accumulate the simulated driving steps in double
precision. The finish order and lap splits use the instant each car's
centre crosses the line, interpolated between successive positions.
Any time left in the step continues into the next lap. The replay bar
and result card share the same finishing time.

[Replay](replay.sq) stores the inputs and the duration of each driving
step in memory. Each car runs the physics again with that timing.
If a display refresh falls inside a recorded step, the cars take the
part of the next command needed to reach that instant. The next refresh
resumes from the exact recording boundary. The camera, spray and glass
advance only by the unseen time. Wheel and wiper motion starts at the
last displayed position. This also applies to replays of a lesson.
A slower display can combine several steps in one picture. You can
move the camera and listen to the co-driver without changing the saved result or setting a new best lap.
Seek points hold the chassis, bent panels, wheels, driving settings,
gauges, race clock and co-driver state every two seconds. A jump resumes at the preceding
point and clears transient tyre marks, spray and glass droplets. After
512 points the game keeps every second entry and doubles the interval.
Starting another race, returning to the garage or closing the page
clears the recording. The 262,144-step limit fits just over 18 minutes
at 240 Hz. A longer run still counts, with the replay button omitted.

Two independent switches control shifting and driving assists. Tap them
in the garage or use the keys there and during a race.

- **M** selects manual or automatic shifts. In a race Q and E take manual
  control and shift down and up. On a controller use the west face button
  (X on Xbox) to switch and the bumpers to shift. Manual mode adds minus
  and plus buttons to the touch pad. The driver operates the clutch during
  gear changes and rejects downshifts that would over-rev the engine.
  Hold the brake at walking pace to reverse.
- **Shift**, **Z** or **Clutch** holds the clutch down in either mode.
  Pull the right stick down to depress the pedal gradually. On the Trueno, BMW
  or Escort, enter a bend with revs to spare. Turn in, keep the throttle
  open, dip the clutch briefly and let it back up. Catch the tail as
  the driven wheels take the load. A kick on a front-drive car puts
  that torque through the steering wheels and can push the nose wide.
  A short pause in automatic changes gives the tyres time to catch.
  The pedal changes the friction limit in the crank and axle solver.
  Only the resulting slide, catch and exit can earn drift credit.
- **T** or a click of the right stick toggles countersteer, yaw damping,
  throttle modulation and anti-lock braking. They help by default.
  With assists off, feed in the throttle, catch a slide with opposite
  lock and back off the brakes if the tyres lock. The stick has full
  steering travel at speed. Keyboard and touch keep a speed-sensitive rack.

Recovery starts you in first and preserves both switches.

Tap **J**, push the right stick left or touch the centre of the windscreen
to wash off a splash. Hold for more water. The pump runs for at least
0.54 seconds. Both wipers switch to high, return to park twice after
the spray ends and resume their rain setting. The washer is recorded
with your driving inputs. You can also freeze the spray with **O**.

The driver blips the engine when you pick a car. Hold the throttle during
the countdown to build revs. The driver engages the clutch at green.
With assists on, the driver targets the lower of peak torque rpm and
60% of the limiter. With assists off, watch the rev counter and ease away
from the fuel cut. The crank and flywheel inertia values are estimates.

Follow the arrow above the dash. The number grades the corner from 1 (tight)
to 6 (fast). The distance counts down to its apex. Brake early in a straight
line and ease the throttle back in as the road opens. A well-driven Toyota can
beat the more powerful BMW through the bends.

## Photographs

Press **O** or choose **Photo** in the game bar. This stops time in the
garage, on the road and in replays, including halfway through a recorded
step. **C** cycles through Current, Orbit, Passenger, Shoulder, Dash,
Helmet, Hands and Glass. **R** restores the starting view and settings.
**H** hides the controls. Press it again or tap the picture to show them.

Drag to orbit. Shift-drag or use two fingers to move the subject in the
frame. Pinch or scroll to move closer. With a keyboard, use the arrows,
WASD and the plus and minus keys respectively. Moving the camera or
changing the lens from Current switches to Orbit.

From Passenger through Glass the camera stays on its mount. Drag or
use the arrows to aim. Pinch or scroll to zoom. Try Helmet for the
driver's line of sight and reflections, or Hands during an upshift.
The camera crosses the cabin with the wheel when you change cars.
Hands follows the reach to the floor lever, column shift or handbrake
and focuses on the visible glove on that side. If the glove disappears
behind the wheel, the other hand takes priority. Aim away from the
default Hands composition to put autofocus back at the centre.
Helmet focuses through the visor on the nearer visible eye. To focus
on the reflected instruments or the shield itself, tap the visor.

Glass looks forward from just to the passenger side of the centreline.
It starts with a 42 mm lens focused on the windscreen. Aim at a splash
and zoom in to see the rim break up. On any cabin mount, tap a bead to
focus on the pane at that point. Tap through a clear patch to focus on
the car or road beyond. A wiper or hand closer to the lens still takes
priority. Switch focus back to Auto in Glass to follow the middle of
the pane as you reframe.

- The brackets change the lens from 16 to 135 mm in Orbit and 10 to
  112 mm on a mount. A longer lens narrows the view.
- Click or tap a subject to focus. Comma and period fine-tune the
  distance. Select Focus again to return to automatic focus. Inside
  the car this normally uses the subject at the centre of the frame.
- Q and E open and close the aperture. A lower f-number gives a shallower
  depth of field. The original first-person driving view has fixed focus.
- Z and X change the exposure in thirds of a stop. Each setting on the
  strip can also be selected and adjusted with the minus and plus buttons.

On a controller, push the right stick up briefly and release. Orbit with
the left stick, pan with the right and move in and out with the triggers.
Use the D-pad for lens and aperture, and the bumpers for exposure. Y
cycles cameras, X hides the controls and Menu resets the shot.

Hold still until **Ready** for the cleanest image. Enter, A or **Save PNG**
downloads just the picture. A draft can be saved after the first nine
samples. Press O, Escape, B on a controller or **Resume** to drive again.

[The lens](pupil.ts) traces a different ray through the aperture on
every sample. An offset projection keeps the chosen plane sharp as
the eye moves. The renderer averages the light before tone mapping,
with up to 65 samples for a long lens. Each ray sees the same simulation
time, including airborne stones, water on the glass and the driver's
grip. On a cabin mount, each sample intersects the raked windscreen
from its own position in the aperture. The renderer bends the light
through the water and adds the dashboard reflections before accumulating
the exposure. This lets a bead stay sharp against a blurred road or
spread out over a sharply focused tail lamp. The airflow over a side
window comes from the velocity along that car's own centreline, so
a cut or a freeze preserves the streaks.

## Cars

### Drift Cup preparation

The tuned 601 has a replacement 180 km/h dial. Factory keeps the original 120 km/h dial.

The competition builds in [fleet.sq](fleet.sq) are fictional. Each has
a limited-slip differential, a new final drive and a scaled torque curve.
Mass, wheelbase, driven axle, individual gear pairs and engine speeds
stay with the original car. The 601 needs the most extensive conversion
to race in this field. Its Cup build also assumes a lower centre of gravity,
firmer springs and dampers, and reduced aerodynamic drag.

| Cup car         |   kW | Final drive |
| --------------- | ---: | ----------: |
| Sprinter Trueno | 96.5 |        4.94 |
| 325i            |  113 |        4.74 |
| Golf            |   96 |        4.10 |
| Escort          |   94 |        3.44 |
| 205             |   89 |        4.45 |
| 601             | 66.5 |        2.26 |

The tuning targets roughly nine seconds from idle to 100 km/h on a level,
dry gravel straight and about 185 km/h in top gear under the same conditions.
Each car runs the same contact and drivetrain simulation throughout a race.
Standings have no effect on engine output or tyre grip.

On a fast bend an opponent estimates sideways slip at the driven axle
from the car's velocity, yaw rate and steering angle. A rear-drive driver
eases off as the tail starts to slide. A front-drive driver does the
same when the front wheels start to push wide. They keep some throttle
to avoid abruptly shifting the load forward.

[drift.sq](drift.sq) measures the angle between the nose and the velocity
of the car. A slide can earn time from 7 to 40 degrees, with the strongest
reward between 17 and 30. The car must move forward along the bend at
10 m/s or more. Countersteer, release the handbrake and settle the car
below 5.5 degrees for 0.23 s to bank it. Turning directly into an opposite
slide also counts as a catch. Alternating bends within five seconds link
up to five slides. A spin, impact, excursion off the road or recovery
loses pending time. Repeating a stretch never earns credit twice.

[timing.sq](timing.sq) records each individual crossing, subtracts banked
time and ranks the field on corrected time. An unfinished rival can still
win. Even including pending credit, each second of play adds at most
0.88 s to the award. Your position is certain once the last challenger
finishes or its minimum possible time exceeds yours. A separate copy of
the field then advances in short batches to time the remaining arrivals.
The order uses the unrounded times. The finish camera and replay keep
their own clocks.

### Factory

These are representative period road trims. [fleet.sq](fleet.sq) holds their
dimensions, mass, driveline and engine data. The links below identify the
model families and the output figures used as reference points. PS is metric
horsepower. Market, body, equipment and test standard matter, especially for
the Japanese gross output of the 4A-GEU.

| Car                                                                                                                                      | Engine                   |  PS |    Nm |   kg | Wheelbase | Drive | Gears |
| ---------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ | --: | ----: | ---: | --------: | ----- | ----: |
| [1985 Sprinter Trueno GT Apex](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=29) | 1587 cc inline four      | 130 |   149 |  940 |   2400 mm | Rear  |     5 |
| [E30 325i](https://www.bmwgroup-classic.com/en/models/bmw-classics/product-description-page.ad-110-1.bmw-325i-e30.html)                  | 2494 cc inline six       | 171 |   226 | 1120 |   2570 mm | Rear  |     5 |
| [Golf II GTI 8V](https://www.volkswagen-newsroom.com/en/engine-versions-golf-2-gti-profile-19504)                                        | 1781 cc inline four      | 112 |   150 |  920 |   2475 mm | Front |     5 |
| [Escort Mk I RS2000](https://www.rsownersclub.co.uk/rs-marques/escorts/escort-mk1/mk1-rs2000/)                                           | 1993 cc inline four      | 100 | 145.1 |  900 |   2400 mm | Rear  |     4 |
| [205 GTI 1.6](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=8)                      | 1580 cc inline four      | 105 | 134.4 |  850 |   2420 mm | Front |     5 |
| [Trabant 601 saloon](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=63)                                | 594.5 cc two-stroke twin |  26 | 53.95 |  615 |   2020 mm | Front |     4 |

- The early three-door Japanese GT Apex uses the T50 manual with the
  4.30 final drive. Toyota's Japanese catalogue on page 29 gives separate
  figures for vehicle weight (940 kg) and loaded weight (1215 kg).
  The [English archive](https://www.toyota-global.com/company/history_of_toyota/75years/vehicle_lineage/car/id60009032/index.html)
  labels the larger figure as curb mass. The catalogue also gives
  15.2 kgf·m at 5200 rpm and 130 PS at 6600 rpm.
- The [E30 gearbox](https://www.e30zone.net/e30wiki/index.php/Gearbox)
  uses the Getrag 260 ratios. The 325i is the early non-catalyst version.
  The Golf takes its engine data and [dimensions](https://www.volkswagen-newsroom.com/en/vehicle-data-golf-2-gti-profile-19503)
  from Volkswagen's Golf II GTI profile. The Escort uses the RS Owners Club's
  four-speed and 3.54 axle. The 205 uses the DIN figures in the
  [1985 sales brochure](https://www.site.205gticlubdefrance.fr/brochures).
- The Trabant follows pages 62–65 of the 1987 factory handbook. Its
  unloaded front axle carries 363 kg. A one-way clutch lets the engine
  drop to idle on overrun in fourth. At 4200 rpm the four gears with
  the 3.95 axle give roughly 27, 47, 72 and 100 km/h before tyre slip.
  [Figure 20 on page 17](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=18)
  shows the dash linkage. The grip swings up for second and fourth and
  pulls out from the dash to reach third and fourth.
  The cover shows the tapered grille and rectangular indicators.
  [Figure 60 on page 51](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=52)
  shows the three rear bulbs. Braking lights the lowest bulb and moves
  the red glare and reflection down with it.
  [trabant.sq](trabant.sq) models the raised wings, domed bonnet badge,
  bright seams and boot catch. The ivory saloon uses the supplied
  front three-quarter photograph, the
  [601 S](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_I.jpg)
  and [the rear three-quarter view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_back_view.jpg).
  The East German registration is fictional.

[fleet.sq](fleet.sq) uses the **standard manual** column of the following
FIA homologation forms. The pairs are driven teeth over driving teeth.
The rear-drive cars run through a constant pair unless fourth gear
locks the input and output shafts together. The reverse idler changes
direction and cancels in the ratio. Ford offered two final drives.
The 39/11 pair is the one listed as 3.54 on the standard car.

| Model and source                                                                              | Constant mesh | First | Second | Third | Fourth | Fifth | Reverse | Axle  |
| --------------------------------------------------------------------------------------------- | ------------- | ----- | ------ | ----- | ------ | ----- | ------- | ----- |
| [Trueno A-5275 p. 6–7](https://historicdb.fia.com/car/toyota-sprinter-trueno-1600-gt-3d-ae86) | 33/23         | 35/14 | 31/22  | 27/28 | Direct | 21/35 | 34/14   | 43/10 |
| [E30 A-5292 p. 6–7](https://historicdb.fia.com/car/bmw-325-i-0)                               | 34/26         | 41/14 | 37/22  | 30/28 | Direct | 26/42 | 37/14   | 40/11 |
| [Escort Group 1 No. 5566 p. 11](https://historicdb.fia.com/car/ford-escort-rs-2000)           | 34/18         | 29/15 | 25/24  | 21/29 | Direct | —     | 31/16   | 39/11 |
| [Golf A-5212 p. 6–7](https://historicdb.fia.com/car/volkswagen-19-golf-gti)                   | —             | 38/11 | 36/17  | 39/27 | 35/31  | 42/47 | 38/12   | 66/18 |
| [205 A-5213 p. 6–7](https://historicdb.fia.com/car/peugeot-205-gti-0)                         | —             | 43/13 | 32/17  | 34/25 | 31/29  | 32/37 | 40/12   | 65/16 |
| [601 Group 1 No. 5630 p. 10](https://historicdb.fia.com/car/veb-trabant-601-0)                | —             | 49/12 | 44/19  | 38/25 | 32/29  | —     | 46/12   | 75/19 |

The engine curve interpolates rated power and peak torque. The solver adds
a 75 kg driver to the kerb mass. Final drives, rolling radii and weights represent
one production configuration per car. Centre of gravity, axle split, suspension, grip, drag,
clutch and differential behaviour are estimates. The rally equipment, tyre
choice, shift scheduling, brake and steering assists are game settings.
Keyboard and touch steering build up over a short press. Holding a turn
adds up to 1.6° of wheel angle through fast bends. Both recentre on release
and use a smaller maximum steering angle at speed. The stick
accepts a continuous position. Neither control reads the racing line.

### Steering

Drift Cup keeps the 9.4 to 1 rally rack for quick countersteering.
Factory uses a separate rack for each car. You can try either on the
grid with the clutch open. Turn in one direction through the countdown
to watch the driver pass the rim between hands.

| Factory car                                                                            | Centre ratio | Turns lock to lock | Inside wheel | Outside wheel |
| -------------------------------------------------------------------------------------- | -----------: | -----------------: | -----------: | ------------: |
| [Trueno A-5275](https://historicdb.fia.com/car/toyota-sprinter-trueno-1600-gt-3d-ae86) |         18.6 |              ≈3.70 |        38.5° |         33.5° |
| [325i A-5292](https://historicdb.fia.com/car/bmw-325-i-0)                              |         21.4 |                  4 |       ≈41.3° |        ≈33.9° |
| [Golf A-5212](https://historicdb.fia.com/car/volkswagen-19-golf-gti)                   |         20.8 |               3.83 |          39° |         33.3° |
| [Escort No. 5566](https://historicdb.fia.com/car/ford-escort-rs-2000)                  |       ≈16.66 |                3.5 |       ≈44.4° |        ≈32.7° |
| [205 A-5213](https://historicdb.fia.com/car/peugeot-205-gti-0)                         |         22.1 |                3.8 |       ≈35.9° |        ≈27.1° |
| 601                                                                                    |         17.8 |                2.5 |          35° |        ≈26.3° |

[rack.sq](rack.sq) uses the Group A ratios from item 804 as the
on-centre values. The angles in the last two columns are at full lock.
The figures marked ≈ are estimates or rounded factory references.

- The Toyota uses the manual steering column of the
  [FA-3 alignment table](https://files.aeu86.org/manuals/AE86Manual.pdf#page=50).
  At an outside angle of 20°, the other wheel turns 21°.
- The BMW uses the [standard power rack](https://www.e30zone.net/e30wiki/index.php/Steering_Rack_Conversions)
  and the rear-wheel-drive saloon column of
  [BMW 32-1 and 32-2](https://charm.li/BMW/1987/325i%20%28E30%29%20L6-2494cc%202.5L%20SOHC%20%28M20%29/Repair%20and%20Diagnosis/Steering%20and%20Suspension/Alignment/Specifications/).
  At 20° inside, the difference is 1°40′.
- The Golf uses the [mechanical steering box](https://workshop-manuals.com/volkswagen/golf-mk2/running_gear/technical_data/steering/),
  [front wheel stops](https://workshop-manuals.com/volkswagen/golf-mk2/running_gear/technical_data/running_gear/)
  and [alignment table](https://workshop-manuals.com/volkswagen/golf-mk2/running_gear/wheels_tyres._axle_align/wheel_alignment/wheel_alignment_specifications/).
  The model treats the 1°20′ difference as measured at 20° inside.
- The Escort uses No. 5566, p. 6, item 62 and the
  [RS Owners Club](https://www.rsownersclub.co.uk/rs-marques/escorts/escort-mk1/mk1-rs2000/)
  kerb diameter of 29.7 ft. The estimate puts the outer tyre edge on
  that circle and assumes pure rolling.
- The 205 uses the turns in the [1985 brochure, p. 8](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=8).
  Its outside tyre sweeps a calculated radius of 5.41 m. The brochure
  quotes 5.40 m overall.
- The 601 uses VEB Sachsenring's _Reparaturhandbuch für Personenkraftwagen
  Trabant 601_, 12th edition, pp. 9–10. At 20° inside the other wheel
  trails by 2°44′. The model assumes ideal Ackermann geometry at the
  published maximum inside angle.

Between these data points the geometry is an approximation. The
centre angle uses the mean cotangent of the two wheel angles.
Half their cotangent difference varies with the square of that centre
angle to match the two measured pairs. The Escort, 205 and Cup cars
use ideal Ackermann geometry throughout. Where both the wheel stops and
the turns are known, a smooth curve joins the centre ratio to the stops.
The same knuckle angles steer the tyre forces, visible hubs, brakes and spray.

With the tyres scrubbing in place, the driver accelerates the rim at up
to 48 rad/s², feeds it at 3.45 rad/s (4.5 on the power-assisted BMW in
Factory) and slows it down to stop on the intended angle. This gives
roughly 1.48 seconds from centre to full lock on the Cup grid. The rate
increases as the tyres start rolling. Above 6 m/s the driver can let
the wheel run back quickly through the gloves when catching a slide.
These speeds and the interpolation between the service measurements
are game settings. Both cameras and the steering gauge read the rim
rotation from the same physics sample.

[rack.sq](rack.sq) moves the hands
independently. During a long turn, one hand guides the leather while the
other grips it. Both settle when the driver holds the wheel steady.
The palms roll about the rim as the elbows rise, feeding a fresh grip
before the lower hand reaches the lap. A two-bone solve keeps each cuff
in line with the forearm. The driver tucks the outer elbow under the
window on the upstroke, allowing for the narrower 601 door. The column
lever and the fingers use the same path in the exterior and cabin views.

With a hand on either lever, the door-side hand follows one point on
the leather through a 70-degree stroke. Beyond that reach, the rim
slides through the palm. The hand waits for the returning fingers to
grip before moving back into the two-handed sequence. Holding the wheel
still for 115 ms allows a fresh grip in the middle of a stroke.

For the views inside the car and alongside it, the renderer saves all six
driver poses once per displayed frame. It solves the joints again for the
previous pose to follow the motion of the hands, controls, feet and helmet
through temporal filtering and motion blur. A camera cut clears that history.

All six rally builds have an upright handbrake. The inboard hand lets go
of the wheel, wraps the grip and pivots the lever. If a change follows,
the driver opens the fingers and reaches straight for the selector.
The elbow guides the open hand over the tunnel. A hand leaving the
rim sheds its angular speed as the fingers open, so a fast correction
with the other hand cannot throw the wrist sideways. The outside hand
keeps steering. Its grip on the leather follows the rack.

The [linkage](rack.sq) gives the trip from rim to lever about a quarter
of a second. The hand finishes that reach before crossing to the other
lever, and the brake returns to its stop before the hand lets go. Each
completed grip carries the floor lever through its gate in 87 ms or
the column lever in 120 ms. The driver finishes a throw already under
way before responding to another selection. The forward gears and
handbrake respond to the controls independently of the visible hand.
Even a short tap can play a complete pull.

In and out of R, the actual selector controls the clutch and the
switch at each tyre step. Both the car and driven wheels must slow
below walking pace. The driver holds the clutch open and takes
181 ms through the floor gate or 228 ms through the column gate after
reaching the lever. The 601 driver presses the rod beyond first and
turns the lever down as in
[figure 20 of the handbook](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=18).
The 601 linkage travels from 41 to 72 mm and seats in R at 96 mm.
The compact trip unit sits higher and to the right, with two rows of
three switches under it. The cockpit, exterior and visor reflection
use the same mount. The Toyota uses the gate across from fifth.
The other rally cars use
a left-hand lockout. These distances and timings are estimates. The
reverse switch closes late in the throw and opens as the driver
leaves the slot. The foot brake works while backing up, so the white
and red lights can shine together.

The floor shifter
has a 42 mm ball, with the centres of the rubber bellows following the
shaft at each fold. The driver cups the ball from above and rolls the
forearm as it crosses the gate. The 601 driver tucks the elbow in
to reach the lower positions on the steering column.

[footwell.sq](footwell.sq) fits the suit legs, driving shoes and three
floor-hinged pedals to the bucket seat. The left foot operates the
clutch on starts and shifts and disengages it when the driven rear axle
locks. The right shoe lifts off the accelerator before moving to the
brake. Braking takes priority in the animation if both pedals are held.
The 601 pedal box sits 61 mm farther back to clear its front arches.

The eye sits relative to the body, independent of front axle load.
At speed the driver looks ahead along the road and follows the direction
of travel during a slide. A damped head turn follows that point. The
first-person camera follows one fifth of the turn, with the wheel,
dashboard and mirrors moving in the same frame. The gaze is purely
visual and does not affect the steering, pace or drift score.

The driving view draws the selected car's actual fascia, door linings,
bulkhead and carpet from the same index buffer as the exterior. It also
uses the tunnel, legs, boots and hinged pedals from the driver mesh.
The two views share the steering column, panel mount and gear linkage.
The open driving view leaves out the cage and upper body. The optional
surround uses the outer windscreen mesh's exact opening and the same
moving eye. It has its own inner weatherstrip, vinyl and cloth. The bonnet
meets the foot of each windscreen, with 6 mm of overlap at the join.

The road, windscreen and controls share a lens. It opens from about
63 degrees vertically at rest to keep the driver's hands in view at speed.
On tall screens it preserves horizontal coverage down to an aspect
ratio of 0.36. The plane mirror at the top of the windscreen and the convex
door mirror sample one rear camera in body space. A head turn changes the
reflected rays while the camera keeps pointing aft. The two mirrors
approximate close parallax.

The [mirror assemblies](mirrors.sq) share their mounting points and glass
normals across the cockpit and exterior views. The cockpit projects the
whole upper bracket into the top of the display so it fits even on a phone.
The lighting and rear-view rays use the physical positions. The case sizes
and mounting heights are estimates from the front photographs linked in
each car's notes. For example, the 601 mirror centre sits about 60 mm
below the upper edge of the clear glass. The two E30 front views put it
about 115 mm below that edge. The Golf and 205 have a bonded pad on the
glass. The other four have a bracket at the roof. The 601 has a swivel
and two faces for day and night, as described in the [handbook, p. 26](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=27).
The game leaves it in the daytime position.

On the 601 the driver and exterior views share the [door mirror and clip](https://www.trabantwelt.de/Aussenspiegel-Metall-schwarz-Trabant-601/20144)
with [132 by 92 mm glass](https://www.trabantwelt.de/Aussenspiegel-Ersatzglas-Trabant-601-Spiegelglas/21257).
The arm goes from the front edge of the door to the swivel in the
pressed steel. Four planes meet at that swivel. The open cockpit keeps
a short trim panel below it to anchor the clamp. Its height follows
the [1986 road car](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG).
Both housing outlines in that view constrain the reach of the arms.
The [parked saloon](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_side_view.jpg)
has its clips higher on the door. The glass centres on the rally car
are about 695 mm from the centreline and 1029 mm above the road at rest.
These are estimates from photographs.

On the early AE86 a triangular plate follows the slope of the door
glass. The rubber gaiter turns upright at the mirror. The case and
glass have different angles so the glass can face the adjacent lane
on each side. The [front](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex.jpg)
and [rear](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex_rear.jpg)
views of the same three-door show the cover joint and the mirror
sitting just above the belt. The case dimensions and angles are
estimates from those photos and the catalogue. The AE86, 601 and
Mk I Escort share the same door mirror centres across the cockpit,
exterior and distant views. All six exterior cases collect rain and
road spray.

[coach.sq](coach.sq) shapes the steel and Duroplast panels in metres.
Each body has its own plan taper, shoulder, rocker, front and rear flares and
bonnet crown. The lip, opening and wheelhouse all follow the same arch.
The shader uses surface normals sampled across the curved sheet so
reflections follow the wings as the car moves. The panel profiles are
visual estimates within the published dimensions.

The body frame bisects the overall length. Positive z points forward.
Subtracting the front overhang from the rear and halving the difference
places the axle midpoint in that frame. The tyre solver still works from
the centre of mass. Bumper impacts, clipping posts, visible wheels, mud
flaps, wheel tubs and deformation all use the same conversion.

| Body and dimensional reference                                                                                      | Front (mm) | Wheelbase (mm) | Rear (mm) |
| ------------------------------------------------------------------------------------------------------------------- | ---------: | -------------: | --------: |
| [Trueno GT three-door, A-5275 p. 2](https://historicdb.fia.com/car/toyota-sprinter-trueno-1600-gt-3d-ae86)          |        835 |           2400 |       970 |
| [325i two-door, A-5292 p. 2](https://historicdb.fia.com/car/bmw-325-i-0)                                            |        759 |           2570 |       996 |
| [Golf GTI, A-5212 p. 2](https://historicdb.fia.com/car/volkswagen-19-golf-gti)                                      |        806 |           2475 |       704 |
| [Escort RS2000 Mk I, 5566 p. 5](https://historicdb.fia.com/car/ford-escort-rs-2000)                                 |       ~603 |           2400 |      ~981 |
| [205 GTI, A-5213 p. 2](https://historicdb.fia.com/car/peugeot-205-gti-0)                                            |        680 |           2420 |       605 |
| [601 S saloon, handbook p. 65](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=66) |       ~570 |           2020 |      ~920 |

Width at the wheels is a separate measurement from track. Sections 203
and 204 of the forms above give the spans across the wings. The
Trueno measures 1610 mm at the front axle and 1625 mm at the rear.
The 325i has 1632 / 1640 mm at the axles and reaches 1645 mm on the
rear arch. The early Golf's black extensions take it to 1676 / 1680 mm
on the 1665 mm panel layout, within [Volkswagen’s range for the
GTI](https://www.volkswagen-newsroom.com/en/vehicle-data-golf-2-gti-profile-19503).
The Escort has 1550 / 1572 mm wings and reaches 1608 mm at the door
buttons. The shape between sections is estimated from photographs.

The 205 follows [the 1985 road brochure](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=8)
at 1572 mm overall. A-5213 records a wider example at 1589 / 1576 mm.
The 601 follows the handbook at 1505 mm over the bright trim. For these
two cars the test checks overall width without assuming separate figures
at the hubs. It measures the geometry of the wings in both meshes and
on both sides, clear of mirrors and flexible mud flaps.

The Golf uses Volkswagen's 3985 mm road length. The FIA sheet gives
807 and 705 mm on a 3987 mm example, so the model takes 1 mm off each
end. The Escort split comes from the side photograph on the form,
scaled to its 2400 mm wheelbase and 3984 mm overall length. The 601
uses the 3510 mm saloon from the later handbook. The earlier factory repair manual, figure T 1 on page 8, shows
615 and 920 mm on the longer car. The front projection here is estimated
from the [later saloon in profile](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_side_view.jpg).

The 601 S has its own [front panel, bonnet trim and fins](trabant.sq).
The [three-quarter front view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_front_view.jpg)
shows how the wings continue over the lamps and into the trim at the
waist. The [rear view from the side](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_back_view.jpg)
shows the rising lamp housings, the upper vents on the rear pillars and
the flatter arch over the rear tyre. Bumpers and trim varied by year.
The [1986 P 601 S in motion](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG)
shows the painted blades with black ends, polished arch mouldings and
small amber indicators. These follow the slope of the wing below the
round headlamp. The rally seats, cage and door numbers belong to the game.

The side panel runs in a shallow curve from the waist to the wheel
openings. The strips sit over a thin dark seal and turn back into
the wheelhouses. Their ends near the sill stop about 295 mm above
the road at the front wheel and 305 mm at the rear. The other ends
follow the higher aprons. These heights and the small clips on the
trailing edges are estimates from the moving car. The tyre sweep
and the 1505 mm width still constrain the shape.

The [original aluminium grille](https://www.trabantwelt.de/Aluminiumgrill-Original-IFA-Trabant-601/20305)
has eight horizontal slats and fifteen uprights. The
[six fixings](https://www.trabantwelt.de/Aluminiumgrill-Befestigungsset-Trabant-601/21339)
sit in the first and last gaps. The
[pressed surround](https://www.trabantwelt.de/Attrappe-Ausfuehrung-Blechteil-Original-IFA-Trabant-601/20306)
has square upper corners where it meets the bonnet and round lower
corners. The 1986 picture, the
[cream car head on](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_front_view.jpg)
and [from the other side](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_front_view.jpg)
and a [blue 1989 saloon](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_I.jpg)
give an estimated pitch of 16 mm vertically and 55 mm across. The
bright band on each blade spans about 7 mm in the 1986 view. A 5 mm
flat face rolls away on each side to a darker return. The outer
uprights sit about 47 mm behind the centre one. Tests sample the
width of the slats and the openings at both levels of detail.

Below each headlamp a rubber base follows the wing and a polished
flange carries the amber [front indicator](https://www.trabantwelt.de/Blinker-vollstaendig-orange-Trabant-601-1.1/20470).
The [separate cover](https://www.trabantwelt.de/Blinkerkappe-orange-Trabant-601-1.1-IFA/25221)
has broad flutes in the centre and small diamond prisms at the sides.
The prisms lie behind the smooth outer face. They catch reflected
light and fade into an average as the individual cells shrink below
a pixel. The modelled cover measures about 112 by 54 mm, estimated
from the cream and [blue](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_I.jpg)
saloons and the 1986 road car. Both screw heads sit in open notches,
as shown in the [bulb replacement instructions, p. 51](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=52).
The small levers under the two headlight rims face the same way.
These fixed levers represent the lower reflector setting shown in
[figures 17 and 18](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=16).

The bonnet rolls down to a single joint with the surround. The
[Sachsenring emblem](https://www.trabantwelt.de/Sachsenring-S-Emblem-Motorhaube-Original-IFA-Trabant-601/20363)
has a tapered centre stroke and an open ring. The ring spans about
77 mm and follows the curvature of the bonnet. Its size, slope and
position are estimates from the same four views.

The [1989 saloon in profile](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_II.jpg)
and the [straight rear view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_back_view.jpg)
show the convex lid between the two fins. Its upper surface falls below
the bright trim before it turns down behind the lock. The rounded rear
edge and the slope of the arch at the hinge are estimates from those
views and the cream saloon in profile. The two sides of the pressing
share a tangent at the return above the lock.

The [complete rear lamp](https://www.trabantwelt.de/Ruecklicht-mit-Lichtscheibe-Original-IFA-Trabant-601/24933)
has one [red and amber moulding](https://www.trabantwelt.de/Ruecklichtkappe-rot-orange-1-Stueck-IFA-Trabant-601/10068)
over a [three-bulb carrier](https://www.trabantwelt.de/Gluehlampensockel-Ruecklicht-Trabant-601/20663).
The [housing and reflector pocket](https://www.trabantwelt.de/Ruecklicht-Gehaeuse-Trabant-601/20329)
sit against a [raised edge gasket](https://www.trabantwelt.de/Kederplatte-Ruecklicht-grau-TW1-Trabant-601-1.1/25647).
The surround follows the sloping fin. The chrome strip along the wing
meets the upper lip of the lamp. One screw passes through the amber lens. The small red panel below the
brake light is a passive reflector.

[trabant_lamp.sq](trabant_lamp.sq) uses both lamps in the straight rear
photograph, the views from the side and rear quarter, and the two
front quarter views above. The angle of about 11 degrees from vertical,
the 126 mm width at the base, the 38 mm projection of the lens above
the chrome and the 80 mm spacing of the lower bulbs are estimates.
The indicator and the two red sections share their boundaries and
surface normals on both the player's car and the distant cars.

The saloon received a wider B pillar in 1984. The
[later quarter glass](https://www.trabantwelt.de/Seitenscheibe-hinten-fuer-breite-B-Saeule-TW1-Trabant-601-1.1-Limousine/22043)
measures 680 mm across. The
[earlier pane](https://www.trabantwelt.de/Seitenscheibe-hinten-fuer-schmale-B-Saeule-TW1-Trabant-601-Limousine/22044)
was 700 mm wide. Based on the two side views, [sideglass.sq](sideglass.sq)
exposes about 670 mm of the later pane. That leaves an estimated 5 mm
under the seal at each end. The
[wind-up door glass](https://www.trabantwelt.de/Seitenscheibe-vorn-Kurbelfenster-Tuer-Trabant-601-1.1/27219)
has tight lower corners and a much longer arc at the windscreen. The
corner radii are estimates from the photographs. Each piece of side
glass is flat. The winding glass turns in towards the A pillar. Its four
corners were fitted to the side and both three-quarter photographs,
the car in motion and a [second profile](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_II.jpg).
Together the two openings cover about 0.443 m² in side elevation.
The front legs of the cage turn inwards to clear the moving glass.

The game fits the optional pop-out rear windows seen on the road car.
The [handbook, figure 29](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=24)
lists these for the S de luxe. The [drilled pane](https://www.trabantwelt.de/Ausstellfenster-fuer-breite-B-Saeule-Trabant-601-1.1-Lim./22323)
and the [complete pair](https://www.trabantwelt.de/Ausstellfenster-Paar-fuer-breite-B-Saeule-vollstaendig-Trabant-601-1.1-Lim./26668)
show the three fixing points. Two [folded hinge brackets](https://www.trabantwelt.de/Ausstellfensterhalterung-vollstaendig-Trabant-601-1.1-Lim./22322)
mount on the centre post. The [closed catch](https://www.trabantwelt.de/Ausstellfensterscharnier-vollstaendig-Trabant-601-1.1-Lim./25055)
and its [extended linkage](https://www.trabantwelt.de/Ausstellfensterscharnier-einzeln-Trabant-601-1.1-Lim./28916)
show where the handle pivots. [trabant_window.sq](trabant_window.sq)
models the fittings with the glass closed for the wet stage.

The outline and tilt of the quarter light come from the two
profiles, the cream saloon from behind, the moving car and the
[1989 saloon seen from above](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_IV.jpg).
The top of the glass sits about 67 mm inboard of the foot at the
centre pillar. The lower edge turns in about 29 mm towards the boot.
The drilled pane suggests the hinge centres sit 27 mm behind the
front edge, about 176 mm apart along the glass. The catch centre
is about 31 mm from the sloping rear edge. These are estimates from
photographs. The mounting holes in the road photograph fit a slightly
open window, which would move the catch outwards.

The metal between the glass and extractor follows the same stations
as the rear pillar. The tests check the shared edges and normals at
both levels of detail, then look back at the return from the position
of the rear three-quarter photograph.

The black [Trabant script](https://www.trabantwelt.de/Schriftzug-Trabant-Trabant-601-Original-IFA/22329)
and the [601 S badge](https://www.trabantwelt.de/Schriftzug-601-S-Trabant-Original-IFA/21384)
have separate raised faces with open strokes. The
[rear photograph](https://commons.wikimedia.org/wiki/File:Trabbi_601-S_3834.jpg)
gives an estimate of their widths and slope. Scaled against a 520 mm
registration plate, the script spans about 181 mm and the lower badge
about 101 mm. Both rise about 20 mm per 100 mm to the right.

The shape of each wing is an estimate from the photos. The front opening
follows the round housing while the rear wing curves over the tyre. Its
shallower crown and steeper ends also appear on the
[1989 saloon in profile](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_II.jpg).
The bright strips on the 1986 car reach about 682 and 619 mm above
the ground at the front and rear. Both levels of detail keep their
folded edges, which turn back towards the tread above the mudflaps.
The test checks the actual triangles for at least 3 mm of clearance
around the moving wheel. It uses a sphere containing
the tread through any steering angle, and also checks the outside limit
of the rear sidewall at maximum camber. The flange above each screen
curves up by 37 mm at the centre, following the domed roof. The lower
windscreen frame sits 57 mm up the rake from the side window sill,
leaving room for the curve of the bonnet between the headlamps.
On the 601 and the Escort the outside corners of the dashboard turn
inwards to clear the door skins. The mesh checks test each side of
all six cars for exposed dashboard vinyl.

The shoulder rises over the door and falls gently towards the fins.
The curve follows 81 points marked on the dark trim in the
[side view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_side_view.jpg),
the two three-quarter views and the 1986 car in motion. Each
[set of six 20 mm aluminium strips](https://www.trabantwelt.de/Zierleisten-Satz-6-teilig-Aluminium-20mm-Trabant-601-1.1/28018)
has one strip for each wing and one for each door. The model
uses the [black insert](https://www.trabantwelt.de/Zierleisten-Komplett-Satz-Aluminium-20mm-mit-Keder-schwarz-Trabant-601-1.1/28017)
between the polished lips, with an estimated 3 mm gap at each door cut.
The shelf under the glass shares its outer edge with the wing and
door panels, even in the simpler mesh used in the mirrors.
The individual IFA rails measure [995 mm on the front wing](https://www.trabantwelt.de/Zierleiste-Aluminium-20mm-Kotfluegel-vorn-Trabant-601-1.1/24017),
[915 mm on the door](https://www.trabantwelt.de/Zierleiste-Aluminium-20mm-Tuer-Trabant-601-1.1/24019)
and [1435 mm on the rear wing](https://www.trabantwelt.de/Zierleiste-Aluminium-20mm-Kotfluegel-hinten-Trabant-601-1.1/24018).
Measure along the mounting line, including the last turn over the
headlamp. The bright joints locate the upper corners of the door.

The curve down to the black sill and the nearly square lower corners
are estimates from the two side views, the two cream three-quarter
views, the car in motion and the blue saloon from above. The
[driver’s handle](https://www.trabantwelt.de/Tuergriff-links-Kunststoff-mit-Schloss-IFA-Original-Trabant-601-1.1/10168)
and [passenger handle](https://www.trabantwelt.de/Tuergriff-rechts-Kunststoff-mit-Schloss-IFA-Original-Trabant-601-1.1/24645)
have a round button in the broad rear foot. The
[bare moulding](https://www.trabantwelt.de/Tuergriff-Kunststoff-IFA-Original-Trabant-601-1.1/25033)
shows how the grip tapers into the front pad. The photos put the
button about 58 mm forward of the seam and the forward pad about
164 mm from the button. The mesh checks probe the pads, the exposed
lock face and the gap between the grip and the curved door.

The bonnet rises towards the wiper spindles. Seen
[from above](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_IV.jpg),
the rear cut bows forward at both ends. The single black fitting
sits just ahead of it. The
[1986 car](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG)
and the cream saloon show the same arrangement. The parts listing
describes the [original IFA fitting](https://www.trabantwelt.de/Spritzduese-schwarz-fuer-Scheibenwaschanlage-Original-IFA-Trabant/20843)
as a twin jet. The model puts its centre 972 mm forward of the
body centre. The position, housing profile and aiming angles are
estimates from the pictures and the sweep of the two blades.

The [front](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_front_view.jpg)
and [rear](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_back_view.jpg)
views of the cream saloon, both three-quarter views, the side view,
the 1986 car in motion and the 1989 car seen from above give seven
angles on the roof. The 1987
[handbook, p. 65](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=66)
lists a height of 1440 mm. The other dimensions here are
estimates from those photographs. The top of the frame narrows from
1142 mm at the windscreen to 1080 mm at the rear window. The rolled
roof is about 1175 mm wide at its widest point. The gutter follows
a 33 mm bend above each door and rises 40 mm towards the centre of
the windscreen. Its path follows an estimate from 69 points in four
photographs. From above, the lip over the rear glass turns more
gradually than the leading edge above the windscreen. The overhang
beyond the rear header tapers from about 19 mm in the middle to
6 mm at the ends. The underside follows the rubber around the glass.
The headliner follows both curved headers inside. Each rear pillar
carries a vent with two screws and eleven horizontal slots. The
pressing and vent turn inwards together. The flat face of the vent
measures about 84 by 160 mm in side projection.

The [front three-quarter view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_front_view.jpg)
shows where the aluminium strip above the windscreen turns into the
[side channel](https://www.trabantwelt.de/Zierleiste-Dach-Seite-Limousine-Trabant-601-1.1/24706).
A short [IFA sleeve](https://www.trabantwelt.de/Dachzierleistenverbinder-Aluminium-IFA-Trabant-601/29635)
covers the join above each door. The channel ends beside the rear
window, leaving the curved lip above the glass in the roof colour.
The [rear three-quarter view](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_back_view.jpg)
shows the small ledge below the channel. The top of the pillar
flares out to meet the strip, then turns back under the roof.
The lining folds behind the flange of the rear window.
The side frames and pillars share every edge, including the extra
points along the curved windscreen and rear window.

The front seal and the glass opening follow separate curves. The
outside edges of the seal meet the A pillars. The exposed glass tapers
from about 1147 to 1040 mm across and has a slight curve at the foot.
The wet pane, rubber strips and cockpit surround use the same opening.

The boot lid and rear panel lean forward between the two rear wings.
Following the slope of each lamp brings the centre of its brake lens
71 mm lower, 14 mm forward and 7 mm inward from the running lamp.

The [rear silencer](https://www.trabantwelt.de/Nachschalldaempfer-Trabant-601-TW1-Originalausfuehrung/10020)
has two pressed halves and a 35 mm outlet. The seam, pipe bends and
clamps follow the [assembly](https://www.trabantwelt.de/Abgasanlage-Sparset-TW1-Originalausfuehrung-Trabant-601/20533)
and the drawing in _Reparaturhandbuch Trabant 601_, 12th edition,
section 4.7. The 601 carries its fuel under the bonnet.

The [1986 601 S](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG)
shows the tailpipe just behind the left rear tyre. Two more views of
one 1989 car, [in profile](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_II.jpg)
and [from the front left](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_III.jpg),
help place it under the wing. The model puts the mouth 710 mm left
of centre, 236 mm above the road and 274 mm forward of the bumper,
angled 35° left of straight back. These are estimates from photos.
The smoke follows that axis and moves with the outlet under a blow
to the wing or the rear bumper.

The [155 mm ground clearance](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=66)
applies to rigid parts at the design ride height. The rails, pressed
ribs under the guard and two clamps reach this height. The flexible
mudflaps and tow strap hang lower. The intermediate pipe rises inside
a channel as it reaches the engine. A vertical section through the
model leaves about 4 mm between the tube and the floor and 5 mm
between the tube and the guard. The channel and guard are estimates
for the rally conversion.

[glazing.sq](glazing.sq) builds a curved windscreen and rear window
for each body. A tapered grid rounds into four corners with a radius
taken from the model's profile. The glass and the lip of the seal
share the same perimeter, including the arch at the header and the
lower curve at the scuttle. The host checks both directions of every
boundary edge. The basic parabola gives 31.7 mm of wrap at
600 mm from the centre.

The folded edge of each window meets a post under the gutter. On the
liftbacks the return extends halfway down each rear pillar. The two
curves have different spacing near the roof, so each strip uses the
existing points on both parts. The distant side windows keep the points
where the Escort vent, Golf quarter light and BMW and Toyota rear
windows join the posts. The tests check that the metal and the seal
share each edge, including the versions used for reflections.

The front screen of the 601 turns more sharply into the A pillars.
The side view shows a narrow strip of glass ahead of the post, widening
towards the bonnet. To match it and the two front views, the centre
projects 52 mm ahead of the line between the door corners. A sixth-power
term adds 40 mm of wrap at 600 mm from centre with very little change
near the spindles. The roof lip follows the bow and the ends of the
dashboard recede under the posts. These are estimates from the three
photographs.

The fixed rear window of the 601 curves further around the pillars.
In the [rear three-quarter photograph](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_three-quarter_back_view.jpg)
the middle projects over the boot lid. The return is visible even
from the side. The estimate from these views adds a shallow quadratic
bow and a tighter sixth-power bend at the outer edges. The roof follows
the upper bow. The rolled edge of each pillar shares a seam with the
window flange at both levels of detail. The curves and cuts are
estimates from photographs.

The first four positions in the window buffer are unindexed reference
points at the sill and top of each sheet. The cabin samples the actual
triangles for its lighting. The wiper shader bends the subdivided rubber
along the same curve in its current and previous poses. Gravel and
spray strike the triangles, then the wet film integrates in millimetres
along the centre tangent. The driver's dashboard reflection uses that
tangent as a planar approximation.

[roof.sq](roof.sq) sets the upper screen datum. It sits 93 mm below
the crown on the 601 S, 59 mm below on the Escort, 55 mm on the 325i,
58 mm on the Golf, 60 mm on the 205 and 42 mm on the GT Apex.
On the 325i, Escort, 205 and GT Apex the [roof pressing](pressing.sq)
shares its perimeter with the pillars and both glass surrounds.
A shallow crown rolls into a tighter bend above the windscreen and rear window. Each bend takes its final
slope from the pane beneath it. The edge folds over the rubber and
the metal strip tucks behind the pillar before turning down the side.
The host checks the painted return at seven places across each pane.
The 17 mm stand-off is an allowance for the seal in these models.
Inside, a separate dry lining hangs
from transverse bows and tucks above the rubber lip. At the base of each pane the
bonnet or boot curves down to meet the rubber. The host test slices
each of these panels through the seal to check the clearance.

[shape.bands](shape.sq) joins each material separately along a seam.
The wheel arch, roof gutter, window jamb, dashboard vents and Escort
grille have matching positions on both sides of each material change.
The upper weatherstrip runs inside the shoulder of each roof. The
host test checks both strips against the actual window width.
The rubber ends of the Trabant bumpers stand 3 mm proud of the blade
and taper into the paint. The host checks both levels of body detail
for triangles that cross material boundaries.

The rubber around each side window tapers where the frame narrows at
the sill or vent post. Its width is limited by the distance to the two
adjoining edges in the plane of the pane.

The cabin light mask in [aperture.ts](aperture.ts) integrates the actual
side glass onto a 384 × 128 grid. As each projected edge crosses a
texel, its signed height contributes to that column and the next.
A sum along each row gives the clear fraction. Shared edges cancel,
so a small translation of a long horizontal seal changes the light
gradually. The test compares area and centroid to the triangle mesh
before the mask is filtered for the sun and headlamps.

The side windows in [sideglass.sq](sideglass.sq) follow the outlines of
the door and rear quarter of each car. A row of common points joins the
turned pillar, the frame and the glass seal. The door shut line and handle
use the foot of the same centre post. At the edges of each door, bonnet
and boot lid the [paint](shaders/surface.frag) rolls down into the
opening. A pixel can see part of both lips as a joint recedes. The
shader integrates the slope across the pixel and calculates how much
of the opening actually falls inside it, including diagonal cuts. The early Golf has a separate front
quarter light. The E30 reverses the rake of the rear window at the sill.

The [two-tone rails](mouldings.sq), bonnet, [lifting lamps](trueno.sq)
and tail lenses follow Toyota’s Japanese Sprinter Trueno catalogue.
[Pages 4–5](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=4)
show the closed covers, two thin upper slats, amber indicators and
raised name between the upright fins. The
[early three-door in daylight](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex.jpg)
helps locate the ends of the blade and the separate wing repeaters.
[Pages 6–7](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=6)
show the dark arch trim and narrow painted rail.
[Pages 8–9](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=8)
show the raised lamps on a two-door. The three-door GT Apex uses the
[hatch on pages 14–15](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=15)
and the upper set of drawings on
[page 29](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=29).
The wheel centres, window openings, door joints, bonnet and lower apron
share this outline.

The [three-door roof](pressing.sq) meets both screens at the edges of
their seals. Each pillar shares its outer edge with the adjoining window.
The [side glass](liftback.sq) curves out as it rises from the shoulder.
The centre post is about 22 mm outside the straight line joining its ends
at mid-height. The gap between the clear panes narrows from about 183 mm
at 920 mm above the road to 135 mm at 1240 mm. These are estimates from
the two early GT Apex photographs and the three-door catalogue views,
using the wheel centres for scale. They vary with camera alignment.

The [side view of the three-door](https://commons.wikimedia.org/wiki/File:Toyota_E-AE86_Sprinter_Trueno_3door_GT_APEX_%2823122507233%29.jpg)
shows the slight upturn at the rear quarter. A
[front view](https://commons.wikimedia.org/wiki/File:Toyota_SPRINTER_TRUENO_3door_GT_APEX_%28E-AE86-FCMVF%29_front.jpg)
of another early GT Apex shows both headlights raised. Its auxiliary
lamps and wheels differ from the equipment on the game car. The two-door
photographs only inform the shared front end and windscreen.

The lower corners of the [hatch](https://commons.wikimedia.org/wiki/File:TOYOTA_SPRINTER_TRUENO_1600GT-APEX_E-AE86_REAR_IMAGE.jpg)
fold forward onto the wings. Follow the
[left return](https://commons.wikimedia.org/wiki/File:1983_SPRINTER_TRUENO_1600GT-APEX_REAR.jpg)
upwards from the bumper. The shoulder leans in above the wrapped amber
lens and turns across the flattened edge below the glass. The
[right rear view](https://commons.wikimedia.org/wiki/File:Toyota_SPRINTER_TRUENO_3door_GT_APEX_%28E-AE86-FCMVF%29_rear.jpg)
shows the filler door crossing the crease, the low transfer above the
lamp and the red SPRINTER lettering behind its smoked cover. The
[car with a rear wiper](https://commons.wikimedia.org/wiki/File:AE86_%E5%89%8D%E6%9C%9F%E3%83%AA%E3%82%A2.jpg)
also shows where the stamping rises to carry the spindle. The game car
has that wiper. Fitting the views to the wheel centres and lamps gives
about 186 by 166 mm for the filler door and 21 mm of taper on each
lamp over 75 mm of height. These are estimates from photographs.

The [1985 FIA form, A-5275 p. 1](https://historicdb.fia.com/car/toyota-sprinter-trueno-1600-gt-3d-ae86)
shows the three-door from both ends. The
[early GT Apex in colour](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex_rear.jpg)
shows the short flat behind the glass, the dark upper strip, amber
corners, upright reverse inserts and bump stops beside the plate.
The rear clusters lean forward with the liftback. The strip curves
around the back of each wing. The panel radii, lens depths, wiper
dimensions and angles are estimates from those views.

The [three-door moulding diagram, BO-23](https://files.aeu86.org/manuals/AE86Manual.pdf#page=266)
gives the clearances from the painted edges. At the front joint the
wing strip ends 3.7 mm short and the door strip 5.2 mm short. At the
rear joint the door strip stops 1.2 mm short and the rear strip 3.7 mm
short. Both bands follow the cut across a modelled 4 mm panel gap.
Scaling the drawing to the 2,400 mm wheelbase gives about 1,320 mm
between joints at strip height. That spacing, the angles and the depth
of the fold above the black paint are estimates. The ridge follows the
highlight in the [front](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex.jpg)
and rear photographs. The side glass surround shares each edge of
the shoulder between the screen and rear pillar on both meshes.

The painted [bumper strip](mouldings.sq) ends on a diagonal at the
rear wheel opening. The groove stops short of the end. In the colour
photographs the top of the strip steps up slightly against the arch
trim. Its lower edge sits about 480 mm above the road there and rises
to about 490 mm around the back. These heights are estimates from
the three-door catalogue views and the front and rear photographs.
The rubber rolls under the rear floor. The mirror mesh retains the
wheel cut and the rolled corner but omits the shallow groove.

The 330 × 165 mm Japanese plate gives a second scale for the
[rear view](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex_rear.jpg).
The plate leans forward about 14° at the top. The backing, stops,
light slots and shading use that same local frame. Both bulbs sit
beneath the dark trim. The lock is higher up on the curved return.
These angles and offsets are estimates from the photograph, checked
against the three-door on [page 15](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=15).

The [four marks](pictures.sq) on the tail are drawn as separate
outlines. The rear quarter strip repeats the outlined TRUENO name.
The light transfers on the red car are dark on the ivory body.
The [shader](shaders/surface.frag) reads the outlines at close range
and the fraction of each pixel covered by the ink at racing distance.

Select the Trueno in the garage to watch its lamps rise. The driver
waits for the lift before blipping the throttle. Changing class or
event keeps the position of the lamps. They stay up on the stage.
Photo mode freezes the mechanism and bulb temperature with the car.

[Page 18](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=18)
shows a lamp straight on and both covers from above. The model uses a
194 × 130 mm glass face, 533 mm each side of the centre line and 688 mm
above the road at rest. These are estimates from the photographs.
A turned-down lip shades the glass at the open stop and seals the
slot behind the brow when the lamp folds down.

[The light wells](recess.sq) cut through the triangles of the bonnet.
The vertical returns start at the cut edges. The moving assembly
includes the folded cover, housing, reflector, lens and screws. The
fourth component of the packed normal identifies those vertices in
both detailed and reflection meshes. Both ends of a shutter interval
rotate about the same two journals. The crank takes about 0.58 s
for a half turn. That timing, the motor speed and the 4 to 1 ratio of
rod length to crank radius are estimates.

The open stop closes the relay. The dipped beams, mist, road reflections,
lamp scatter and the lenses all follow the warming [filament](filament.sq).
[Two small motors](retractors.ts) sound through the same stereo path as
the car. Their brushes and commutators run at slightly different speeds.
The stop excites the mounting plate again as the switch closes.

[bmw.sq](bmw.sq) follows the early European two-door saloon in
[BMW Group Classic's 325i archive photograph](https://www.bmwgroup-classic.com/en/models/bmw-classics/product-description-page.ad-110-1.bmw-325i-e30.html).
The axle centres, tracks and tyre radii set the scale for the sloping
bonnet, short A pillars, belt line, rear quarter window return and boot.
The steel bumper blades, four recessed lamps and shallow rear clusters
also appear in [A-5292, photos A and B](https://historicdb.fia.com/car/bmw-325-i-0).
[Front](https://commons.wikimedia.org/wiki/File:BMW_E30_front_20080127.jpg)
and [rear](https://commons.wikimedia.org/wiki/File:BMW_E30_rear_20080127.jpg)
views show the panel joints, the two rows of amber lenses that turn around
each rear wing, the raised badge and the twin outlets below the rolled
apron. The [1986 two-door](https://commons.wikimedia.org/wiki/File:1986_BMW_325i_%288890123129%29.jpg)
and [1987 325i](https://commons.wikimedia.org/wiki/File:1987_BMW_325i.jpg)
give two more angles on the roof, the dark centre post and the continuous
bright strip around both side windows. The photo fit uses the width of
the number plate and the axle positions to estimate scale and perspective.
The panel curves, fittings and glass contours are estimates. The roll
cage, harness, mudflaps, tow strap, bonnet pins and rally numbers are
additions for the game.

A [low side view of the 1986 two-door](https://commons.wikimedia.org/wiki/File:1986_%28D%29_BMW_3-Series_Coupe.jpg)
shows the two seals either side of the centre post. Across those six
views, 222 points along the glass edges guided the [window curves](bmw_window.sq).
The sheets bow about 14 mm out from the straight line between the sill
and the roof. The rear edge runs aft to its widest point about 970 mm
above the road, then turns back towards the door at the foot of the
C pillar. One strip of chrome follows both apertures. The [roof pressing](pressing.sq)
and both pillars share their edges with the screen flanges and the
window frames, including in the mirrors.

The [front and rear openings](coach.sq) follow separate profiles on
the early two-door. With the wheels used here, aligning five views
at the hubs suggests about 670 mm from the road to the front lip
and 640 mm to the rear. The game uses 666 and 640 mm at the axles.
The front opening rises towards the bumper. The lower rear lip
wraps over the tyre and turns in towards a higher wheelhouse. The
[semi-trailing arms](wheels.sq) tilt the top of each rear wheel in
as the suspension compresses. The [clearance test](../../../scripts/test-drive.mjs)
checks both meshes through the travel, including the centre caps.
The painted returns are distinct from the shoulder of each flare.
The body spans 1,632 and 1,640 mm at the axles, reaching 1,645 mm
ahead of the rear wheels ([A-5292, items 203 and 204](https://historicdb.fia.com/car/bmw-325-i-0)).

The crease passing under the [door pull](bmw.sq) is formed in the
metal. Each paddle tips outward over a 19 mm deep pressed recess.
The key cylinder follows the surface below it. The side moulding
splits at the front and rear edges of the door. These positions are
estimates from the same five exterior views.

The four 134 mm lenses sit in separate circular wells. The inner
reflector on each side sits 175 mm inboard of the outer one and 31 mm
farther forward. The horizontal slats end at the lamp surrounds, with
six uprights inside each polished centre opening. The wet road reflects
both discs on each side while the outer lamps set the aim of the dipped
beam. For a second check of the spacing, compare the [1986 automatic](https://commons.wikimedia.org/wiki/File:1986_BMW_325i_Automatic_2.5_Front.jpg)
and [another 1986 front view](https://commons.wikimedia.org/wiki/File:1986_BMW_325i_1.jpg).

The [door mirror](mirrors.sq) sits on a triangular rubber base just
above the chrome. Compare the front crease with the two 1986 cars,
then look back at the rim in the [rear view of the same automatic](https://commons.wikimedia.org/wiki/File:1986_BMW_325i_Automatic_2.5_Rear.jpg).
Both cases taper into the hinge. Each has a separate convex glass
aimed from the driving position. The exposed 130 × 86 mm area and
the centre 818 mm off the car's centre line are estimates from the
photographs. The cockpit and exterior use the same fitting.

The [Escort RS2000 homologation photographs, pp. 1, 2 and 5](https://historicdb.fia.com/car/ford-escort-rs-2000)
show the two-door Mk I from three angles. On page 5 the metric figures
give 3984 × 1608 × 1391 mm and a 2400 mm wheelbase. The front and
rear tracks are 1293 and 1313 mm. Across the same axles the steel
wings measure 1550 and 1572 mm. The model puts the widest points at
the door buttons, excluding the mirrors. The 900 kg running mass
allows for fuel and tools above the 865 kg without them on the form.

The chrome quarter bumpers and rear blade set the length. The pair
of slots below the front plate turn into the sloping apron. At the
rear, look above the right-hand stripe for the circular filler
recess. The model estimates a 96 mm opening and a 72 mm cap, with
the lock and the painted surround on the same inclined axis.
The two blue-on-white cars linked below have slightly different
vinyl layouts. The in-game stripes follow the leading edge of the
bonnet and the rise over the rear wing in those views.

The centre pillar starts about 230 mm behind the body midpoint.
A separate triangular vent sits ahead of the roll-down
window. The three panes on each side total about 0.34 m² in the game.

The windscreen bows forward between the wings. The scuttle and
dashboard follow the lower edge around to the A pillars. At the rear
the wide C pillars slope down past the ends of the quarter lights.
To check the shape, project the five window outlines onto the front,
side and rear views. The A pillars, vent divider, upper corners of the
quarter lights and the ends of the rear seal are useful landmarks.
The curves and glass dimensions are estimates from the photographs.

The [roof pressing](pressing.sq) and its [gutter](escort_roof.sq) turn down towards the rear
pillars before the quarter lights end. Follow the bright channel
in the three colour photographs below and the three FIA views. Its
centre rises about 67 mm from the rear tip to the crest, then falls
about 388 mm to the scuttle. These are photo estimates. The crest
of the roof itself is at 1391 mm. Its outer edge shares vertices with
the screen surrounds and the tops of the pillars, including on the
reduced mesh for reflections.

The wings steepen towards the ends while the crease runs almost level
to the lamps. The boot floor turns up behind the rear wheel. For this
live axle the clearance check bounds the tilt by the opposite hub's
remaining travel. The [RS Owners Club](https://www.rsownersclub.co.uk/rs-marques/escorts/escort-mk1/mk1-rs2000/)
specifies seven-inch round headlamps with separate indicators. Each
177.8 mm sealed beam sits behind a narrow retaining ring, leaving
172 mm of clear glass. The centres are 1,124 mm apart and 633 mm above
the road at the reference ride height.

The [white car](https://commons.wikimedia.org/wiki/File:Ford_Escort_RS2000_MkI.jpg)
and [green 1974 car](https://commons.wikimedia.org/wiki/File:1974_Ford_Escort_RS2000_2.jpg)
show the opening from opposite sides. The bright surround is about
103 mm deep vertically across the centre and 202 mm around the lamps.
Four rolled blades at 17.5 mm pitch cross eleven uprights at 75 mm
pitch. The metal behind the lamps sits forward of the radiator bed.
The raised bonnet letters follow the rolled edge at 170 mm intervals.
These placements, the visible aperture and the 120 mm indicator lenses
are estimates scaled from the photographs.

The bonnet gap runs from 675 mm off centre at the scuttle to 551 mm
at the lamps. It is separate from the vinyl stripe. The two photos
above and a [closer view of a Mk I 1100](https://commons.wikimedia.org/wiki/File:1975_Ford_Escort_1100_%2812169484736%29.jpg)
show four fixings at sixteen-slot intervals, with one more slot at
each end. The 51 openings have a 15.24 mm pitch, with 762 mm between
the outer centres. The full [pressing](coach.sq) has rolled edges,
open throats and a recessed floor. The distant car keeps the slope.
These dimensions are estimates from the pictures.

[Motomobil's washer layout](https://www.motomobil.com/kataloge/escort_12/english/escort_12_006.htm)
shows two feed lines at the front of the grille. On this rally car the
two twin jets are sixteen pitches either side of centre. Each stream
starts at the tip of its brass outlet. The break in the slot pattern
follows the wiper spindle on the left-hand-drive shell.

The white car also shows the short arm of the round mirror, the chrome
quarter bumpers and how the vinyl follows the bonnet return.
The front wings turn in just outside the lamp surrounds. The
[pressing](escort.sq) joins the bonnet, sides and lower apron to the
rubber seal around the [grille](escort_grille.sq). Its 132 edges
meet the seal at both ends. The indicator lenses lean with the apron.
In mirrors, six stations per quadrant retain the narrow centre and
the raised ends of the opening. The curvature and the lamp recess
depths are estimates from the white and green cars below.

The Mk I carries round four-inch glasses in shallow chrome cases.
Compare the door fitting in that view with the [green 1974 car](https://commons.wikimedia.org/wiki/File:1974_Ford_Escort_RS2000_2.jpg)
and the [rear view](https://commons.wikimedia.org/wiki/File:1974_Ford_Escort_RS2000_3.jpg)
below. The cases, stalks and foot dimensions are estimates for this
rally pair. The two feet sit opposite one another. The passenger
stalk places its glass 61 mm farther back and 13 mm higher to clear
the vent frame when viewed from the left seat.

Across those three photographs and the homologation views the push
button sits just ahead of the back of the door. The handle bridges a
shallow pressing, with a second, smaller cylinder for the key below.
The model places the centre of the 102 by 94 mm recess 142 mm behind
the body midpoint and 806 mm above the ground. Its depth of about
16 mm and the clearance under the grip are estimates. Both ends of
the casting enter the door skin. The tips of the buttons are 1,608 mm
apart. The wing measurements still apply at the two axles.

On the [1974 two-door car](https://commons.wikimedia.org/wiki/File:1974_Ford_Escort_RS2000_3.jpg)
the smooth rear bumper carries a pair of white lamps. The model
plaque is on the left. The script on the right, the spaced letters
under the lock and the four on the bonnet are separate castings.
[escort.sq](escort.sq) fits their faces to the local slope of the sheet
metal. Badge dimensions, lettering and offsets are estimates from the
photos. The [earlier two-door saloon](https://commons.wikimedia.org/wiki/File:1971_Ford_Escort_1300_L_Rear.jpg)
also shows the boot vents and inset tail lamps.

The 1974 rear view and the opposite view on page 2 show the short
upright face of the boot. The model puts its upper turn above the
lock. The pressing below the plate steps up under each tail lamp,
then rolls under the bumper to about 300 mm above the road. The
56 mm tailpipe exits 372 mm left of the centre line under this return.
The game uses that same exit for exhaust pulses.

The reflectors, stop lamps and indicators share a chrome surround
on either side, with a tighter radius inboard. Their visible widths
are about 76, 93 and 91 mm respectively in the model. The amber end
of the lens takes up just over a third of its width. The two
reversing lamps have their own brackets on the bumper. The section
heights, flange depths, pipe position and trim sizes are estimates
from the photos. The recovery strap and mudflaps are rally equipment.

The 1984 **Golf II GTI** is the 112 PS, eight-valve Type 19E.
[Volkswagen Classic](https://www.volkswagen-newsroom.com/en/golf-2-gti-19841991-19502)
shows the early nose in B2025NR00397 and B2025NR00401 and dates the
extra high beams, red bumper strips and twin tailpipes to the 1985 update.
The launch description and both two-lamp photographs show a fine red
line inside the grille. The same history also mentions a red rim in
the 1985 update. Here the bumper strips stay black.

The red line curves around the two lamps in B2025NR00401 and
[this front view of a 1984 GTI](https://commons.wikimedia.org/wiki/File:1984_Volkswagen_Golf_GTI_%2854189534712%29.jpg).
Both show a thin silver retaining ring, a dark circular lower lip
below the red line and a short vertical panel seam down to the
bumper. The [wing](coach.sq) wraps around the insert. The bonnet
turns down above it. The [red bead](golf.sq) shares both edges
with the grille and curves in towards the bonnet at the top.

For this fit the 178 mm lenses sit 1190 mm apart, 631 mm above
the road. The lower black lips extend 107 mm below the lens
centres and stop just above the bumper. The seven slats sit 24 mm
apart and the GTI badge sits 350 mm to the right of the dark VW
emblem as seen from in front. These measurements are estimates
from the two pictures. The valance rolls under the intake and
the black spoiler widens to meet the arches.

The two round lamps, slim bumpers, front quarter windows, steep hatch,
rear wiper and sloping tail lamp edges in [golf.sq](golf.sq) follow
[Golf II GTI A-5212, photos A and B](https://historicdb.fia.com/car/volkswagen-19-golf-gti).
We matched wheel centres and body corners in both photographs.
Photo B sets the rear trim and single exhaust. The
[1984 Golf CL](https://commons.wikimedia.org/wiki/File:1984_Volkswagen_Golf_CL_1.3_Rear.jpg)
shows how the lamp lenses wrap around the wings. We used the
[1986 GTI](https://commons.wikimedia.org/wiki/File:1986_Volkswagen_Golf_GTi_1.8_Rear.jpg),
[1987 GTI](https://commons.wikimedia.org/wiki/File:1987_Volkswagen_Golf_GTi_1.8_Rear.jpg)
and Volkswagen Classic’s B2025NR00398 to check the shared hatch pressing,
rear glass, black surround and roof spoiler. The hatch angle, radii,
badge positions and wiper geometry are estimates from these views.
The number boards, cage and mud flaps belong to the game.

We used the 520 × 110 mm plate as a scale in those five rear views.
The vertical edges suggest that the top sits roughly 32 mm farther in
than the bottom. Fitting the hatch with one photograph omitted at a
time put the opening between 596 and 602 mm wide. The
[pressed panel](golf_tail.sq) uses a 602 mm mouth and a mounting face
that leans about 17° from vertical. The rolled edge of the pull hides
the two lamps at eye level. Their positions in [mouldings.sq](mouldings.sq)
are relative to the tilted face. The distant car keeps the same slope
and supporting metal behind the plate. The rear window sits over the
recess, so the glass check traces the metal supporting the seal across
the middle 40 mm of the opening.

The front quarter lights retain the early plain seals. Compare the
[left clear assembly](https://www.heritagepartscentre.com/uk/191845241-front-door-quarter-light-with-plain-seal-clear-left.html)
and the [right tinted assembly](https://www.heritagepartscentre.com/uk/191845242b-front-quarter-light-with-plain-seal-green-tinted-right.html).
At half height the opening is about 47% as wide as the pane is tall.
The leading edge bows beside the pillar. The division bar leans a
little towards the nose. The
[1983 three-door](https://commons.wikimedia.org/wiki/File:1983_Volkswagen_Golf_GTi_%2854039%29.jpg)
and [1984 GTI](https://commons.wikimedia.org/wiki/File:1984_Volkswagen_Golf_GTi.jpg)
show how the low screen meets the door and the waist rises towards
the rear. A [second 1984 view](https://commons.wikimedia.org/wiki/File:1984_Volkswagen_Golf_GTi_1.8.jpg)
shows the fixed light, narrow divider and door frame together.

We traced the window openings and rain gutter in nine views, including
the early three-doors, two rear views and Volkswagen Classic photographs
B2025NR00383, B2025NR00398 and B2025NR00401. The shape in
[golf_window.sq](golf_window.sq) is an estimate from those photographs.
Each side pane bows about 10 mm from the straight line between its
extrapolated ends at the waist and roof. The opening tapers further
inward as it meets the rear pillar. The gutter follows the outer crease
of the windscreen pillar and the same edge of the pressed roof in
[pressing.sq](pressing.sq). The two sections share the bend above the
door even in the mirrors.

The small mirrors sit just behind the division bars. The
[1985 three-door](https://commons.wikimedia.org/wiki/File:1985_Volkswagen_Golf_GTi.jpg)
shows the back of the driver's mirror. The 1983 and 1984 photos show
the passenger case, the folding foot and the shallow ridge where the
four faces meet. The 1986 and 1987 rear views show the recess. The
roughly 158 × 110 mm housings, pivot locations and angles in
[mirrors.sq](mirrors.sq) are estimates from those photos. The glass
is set independently inside each case. Its outer end sits deeper in
the recess so the driver can see traffic alongside the car from the
left seat. The lower inner corners just clear the
window scrapers. The casings remain attached to the doors as the driver
moves, so at some screen widths they fall outside a forward view.

[crew.sq](crew.sq) fits the exterior model's front cage legs to each
windscreen. The tube centres sit 77 mm behind the plane of the posts
measured along its normal. The lower bends on the 601 sit another
10 mm aft to clear the return. This leaves space for the 22 mm tube
radius, the bow in the glass and the seal. The geometry test checks clearance at the
front and rear glass and under the roof for all six cages.

The **1985 Peugeot 205 GTI 1.6** follows the 105 PS XU5J in
[Peugeot's French brochure](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=2).
Align the wheel centres on the white car on the first spread. Check
the raked windscreen, short roof, upright B pillar, rounded quarter glass
and swept hatch against the two views in [A-5213, page 1](https://historicdb.fia.com/car/peugeot-205-gti-0).
The two side inserts read 1.6 above GTI. The fuel cap sits to the rear
of the lower one on the right. [peugeot.sq](peugeot.sq) builds the
inclined lights, three grille bars, bright outline badge and yellow
driving lamps from the cover. The rear glass ends above a ribbed insert
and wraparound amber lights. Brochure scan 8 shows the twelve circular
openings, four bolt recesses and flush centre on the 14-inch alloy.

The grille and lights follow the cover, first spread and low front
view in the brochure, plus the 1985 and two 1986 photographs linked
below. Register the front wheels, plate, badge and lamp corners across
the six views. The top of the main glass sits about 65 mm behind
the bottom. Most of the taper is at the grille end. Its centre sits
514 mm off the centreline and 629 mm above the road. These are photo
estimates. The same centre locates the light source in [elements.ts](elements.ts).
The amber lens wraps back under the wing. Look for the two screw heads on
each yellow lamp and the horizontal towing eye below the left one.
Both meshes keep the lower pair in the recesses beside the intake.

[The dimensions on scan 8](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=8)
give a 3705 × 1572 mm body on a 2420 mm wheelbase and 1393 / 1328 mm
tracks. The FIA overhangs locate both wheels in the side elevation.
The 1355 mm crown height and the curves between landmarks are estimates.
To check the upper body, compare the shoulder, roof and all four window
openings across the brochure and front and rear three-quarter photographs.
The model uses twelve camera views to separate the curvature of the
panels from the foreshortening in any one image.

[The roof](pressing.sq) uses the same edge stations as the screen
surrounds and the upper door and quarter frames. Both post edges meet
the rubber returns even on the mesh used in mirrors. Follow the
fine dark gutter from the base of the front pillar to the quarter light.
Compare the aerial with the car in Paris and
[the 1988 side view](https://commons.wikimedia.org/wiki/File:1988_Peugeot_205_1.9_GTI_%286273585178%29.jpg).
The whip measures about 830 mm from the hinge in the model.

Compare the door mirror in [the 1985 photograph](https://commons.wikimedia.org/wiki/File:1985_Peugeot_205_GTi.jpg)
with [the Lane Motor Museum car](https://commons.wikimedia.org/wiki/File:1986_Peugeot_205_GTI_1.6_Lane_Motor_Museum.jpg)
and [the 1986 GTI displayed in Paris](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTI_-_1986_-_Mondial_de_l%27Automobile_de_Paris_2018_-_001.jpg).
The early housing curves into a narrow rubber joint with five folds.
The side profile on the first spread of the brochure and [this rear view](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTI_1.6%2C_white.jpg)
help locate the lip. The exposed glass measures about 117 × 82 mm
in the model, estimated from these images. [mirrors.sq](mirrors.sq)
uses the same mounting point and glass angle inside and outside.

Start at the rear view on [brochure page 5](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=5).
The lower window corners turn up over the rounded shoulders. The rubber
lip at the top follows the roof. Compare the washer jet and the bent
rear arm from the [left](https://commons.wikimedia.org/wiki/File:1990_Peugeot_205_GTi_1.6_Rear.jpg)
and [right](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTI_rear.jpg).
Two [further views](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTi_1.6_%2843165829770%29.jpg)
of [the hatch](https://commons.wikimedia.org/wiki/File:1989_Peugeot_205_GTI_1.9_%2816556791566%29.jpg)
help locate the spindle. Together with [this side view](https://commons.wikimedia.org/wiki/File:1988_Peugeot_205_1.9_GTI_%286273585178%29.jpg),
they show how the hatch seam curves down each pillar to the outer
corner of the indicator. The panel above the lamps rolls forward
and narrows into that seam. The painted lip projects over a single
rubber seal that follows the red lens around the amber corner.
The [rear pressing](peugeot_tail.sq) and the [glass surround](glazing.sq)
share 33 positions and normals on the detailed car and 13 in the
mirrors. Keep the three extra points on each shoulder in the mirror
mesh. A straight line from the wing to the hatch leaves a gap.
[test-drive.mjs](../../../scripts/test-drive.mjs) checks the metal and
seal above each indicator and traces the rear corners of the parcel
shelf and the ends of the window trim against the panel.

The black plates sit on the painted pillar. The lower GTI plate is
longer on the left. On the right it stops beside the grip on the
round fuel cap. The [bare pillar of the 1988 car](https://commons.wikimedia.org/wiki/File:1988_Peugeot_205_1.9_GTI_%286273585178%29.jpg)
shows the two recesses and the opening for the cap. Use the
[white 1.6](https://commons.wikimedia.org/wiki/File:1990_Peugeot_205_GTi_1.6_Rear.jpg)
and [red 1.6](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTi_1.6_%2843165829770%29.jpg)
for the thin red outlines. Only the mounting geometry comes from
the later 1.9. The 206 mm upper plate and 92 mm cap in the model
are estimates from the photographs.

The wing meets the pillar at 820 mm, 28 mm below the base of the
rear window. The lower edge of the side window rises 27.5 mm toward
the door over the next 594 mm. Each side shares 16 edges at the
pillar and 20 under the side window. The distant car keeps eight
at each join. The tests compare the endpoints and normals, trace
the vinyl from the side to check it stays behind the paint and
check both inserts, the lock and the grip from outside.

Match the early rear lights and seven ribs to
[the 1985 catalogue, scan 5](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=5).
[This close view of the 1.6](https://commons.wikimedia.org/wiki/File:Peugeot_205_GTI_1.6_-_Logo_Peugeot_du_bandeau_arri%C3%A8re.jpg)
shows the silver faces and dark edges of the [raised lettering](peugeot_marks.sq).
Follow the curve of the ribs to the red stop lamps and around the
amber lenses. The clear cells are below and inboard. Their centres
locate the reversing lights. The lamps in the [painted apron](peugeot_tail.sq)
sit roughly 12 mm inside the metal. The reflector and rubber gasket
share the edge of each opening down to the last vertex, including
the simplified model seen in the mirrors.

The later rear views help locate the hatch seam, indicator returns
and lower openings. The lamp pattern, side lettering and wheels
follow the early 1.6. Proportions between identifiable landmarks
are estimates. The rally plates and competition trim are fictional.

[mouldings.sq](mouldings.sq) records the positions and widths of the
rear registration lights on the plate. On the Mk I Escort, two lights in
the top of the chrome bumper shine upwards. The other five cars carry
the lenses above the plate.
[registration.glsl](shaders/registration.glsl) integrates each lit strip
over the part visible to the pressed surface. Front plates receive only
the surrounding light. The European series and the two-line 品川 55
plate share the last two rows of the lettering atlas. Curves in
[pictures.sq](pictures.sq) give the dies rounded shoulders. Nearby,
the distance field also supplies the rise of each numeral in millimetres.
At race distance, the normal flattens out and the ink keeps its
filtered coverage.

[coach.sq](coach.sq) presses the finger recess into the door skin on
the Trueno and 205. A ring of closely spaced vertices joins the original
panel along shared edges. [mouldings.sq](mouldings.sq) sets a black liner
in the Trueno, leaves the 205 recess painted and mounts each lock on the
curve of the door below the pull. The estimated depths are 15 and 22 mm
respectively. The rolled edge has a smoother underside where the fingers
meet it. Wet trim, including the metal bezels, picks up beading alongside
the painted steel.

The door placard and helmet carry the same pair of racing numerals.
The original Apex Rally ridge, lettering and digits have closed outlines
in [pictures.sq](pictures.sq). They share the blue and alpha channels of
the lettering atlas. A scanline counts crossings through each outline,
including the counters in 6 and 8. The resulting signed distance and ink
coverage let [surface.frag](shaders/surface.frag) filter along the door
when the car passes at a shallow angle. Each placard follows the slope
of that car's trim and picks up water, dirt and scrape marks.

[crew.sq](crew.sq) builds the seated driver and steering assembly.
[bucket.sq](bucket.sq) shapes the two reclined seats. Each shoulder strap
runs from the central release over the driver's suit, through a radiused
slot and around the crossbar. [suit.sq](suit.sq) builds the webbing,
adjusters and stitched collar in seat coordinates so the same harness
can switch driving sides. Braking and cornering load the driver's
shoulders against the belts. The lap straps and the wraps around the
crossbar stay anchored. Both views solve the arms from the moving
shoulders to the hands. A slow breath raises the collar by up to
2.4 mm and follows the stage clock, including slow motion and seeks.

[helmet.sq](helmet.sq) forms the shell, gasket, smoked visor and catches.
Each driver wears their car number on the helmet. Up close, the
[visor shader](shaders/visor.glsl) follows the viewing ray through both
sides of the curved shield. It intersects the brow, lids and bridge
inside the balaclava and shades each cornea separately. A curved
clear cap meets the white of the eye. Light bends at both sides of
the cap before reaching the iris, changing the apparent shape and
size of the pupil. The eye reflects the trees through the panes. A
small highlight near the top edge of the windscreen helps the gaze
read at a distance. The pupil follows the road sooner than the helmet. Its direction is relative to
the driver's head after pitch, yaw and roll. The blink timing follows
the stage clock through camera changes and replay seeks. The facial
dimensions and shield thickness are visual estimates.

[Reflections](shaders/shield.glsl) on the player's helmet follow the
windows of the selected car. Rays blocked by the roof and pillars see
a dark lining. In the passenger, shoulder and dash views, the curved
visor also reflects the two moving displays and the shift lights.
The ray passes the steering rim and hub and follows the
[panel mounts](shaders/panel.glsl) back to the instrument faces. This
approximation omits the spokes and hands. The lighting pass accounts
for absorption and repeated reflections within the polycarbonate,
including the longer path through it at grazing angles.

[driver.sq](driver.sq) makes the sleeves, palms and
individual fingers at two resolutions. The fingertips carry rounded caps
with a shared normal at each pole. Both views sample the same leather,
perforations, stitching and cuff embroidery in [textile.glsl](shaders/textile.glsl).
They use [steering.glsl](shaders/steering.glsl)
to solve the 317 mm upper arm and 307 mm forearm from the hand positions.
The two halves of a sleeve share a ring at the elbow. Each lengthwise
strip of fabric follows a pair of quadratic curves that meet with the
same tangent there. The inner cloth compresses as the elbow closes,
while the stripe rolls onto the outside of the arm. The fabric weave
and double stitching continue over the seam.
Each grip follows the oval cross-section of the
rim, including the thicker pads behind the spokes. The cuff, woven strap
and embroidered tab curve around the same wrist. Three joints in each
finger open before the wrist clears the rim. The shifting hand closes on
the correct side of the wheel before the lever crosses neutral. The 601
driver rotates the wrist with the column lever. The fly-off handbrake
on that car tilts about 4.6° further forward to leave the right
forearm clear in first and third. Both views keep the hand
on the lever between consecutive downshifts. Each car has its own spokes, horn pad and
lettering in [cabin.sq](cabin.sq). These are interpretations of period
designs fitted to a shared 350 mm rally wheel. The **601** keeps its
column lever. The **Escort** spokes are drilled through, with light falling
on the bevels as they turn.

[wheels.sq](wheels.sq) builds a separate brake assembly for each axle.
The calipers stay on the steering knuckles as the rims turn. The model
uses these disc diameters and drum bores, in millimetres.

| Car                                                                                         |      Front |       Rear |
| ------------------------------------------------------------------------------------------- | ---------: | ---------: |
| [Trueno A-5275 p. 9](https://historicdb.fia.com/car/toyota-sprinter-trueno-1600-gt-3d-ae86) |   234 disc |   231 disc |
| [325i A-5292 p. 9](https://historicdb.fia.com/car/bmw-325-i-0)                              |   260 disc |   258 disc |
| [Golf A-5212 p. 9](https://historicdb.fia.com/car/volkswagen-19-golf-gti)                   |   239 disc |   226 disc |
| [Escort RS2000](https://www.rsownersclub.co.uk/rs-marques/escorts/escort-mk1/mk1-rs2000/)   | 244.5 disc | 203.2 drum |
| [205 A-5213 pp. 8–9](https://historicdb.fia.com/car/peugeot-205-gti-0)                      |   247 disc |   180 drum |
| 601, VEB Sachsenring _Reparaturhandbuch Trabant 601_, 12th edition p. 10                    |   200 drum |   200 drum |

Every car has a different wheel face. The models interpret the optional
14-inch alloy in the [GT Apex equipment list](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=30),
the BMW archive car's [6J × 14 bottletop alloy](https://www.e30zone.net/e30wiki/index.php/Wheels),
the fourteen openings and dark centre cover in the Golf's A-5212 photo,
the pressed steel wheel on the Escort, the
[205's twelve-hole wheel](https://www.site.205gticlubdefrance.fr/_files/ugd/dbbe47_32aa701eb34649fabbfa6321b3ef1fbf.pdf#page=8)
and the 601's exposed [steel rim and bearing cap](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_side_view.jpg). The Escort and Trabant use 13-inch rims.

The Trueno uses the optional [5.5 JJ × 14 alloy](apex_rim.sq). Compare
the two wheels on [page 30](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=30)
with the four broad openings visible on
[pages 6–7](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=7).
The [front](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex.jpg)
and [rear](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex_rear.jpg)
photos show all four wheels of the same car. The bolt circle is 114.3 mm.
Using the outer lip and nuts as landmarks in those views gives a cap face
about 13 mm proud of the lip and a dish about 30 mm deep. The model
estimates those contours, socket depths and edge radii from the photos.

On the 325i the eighteen flared slots sit between a shallow rolled lip
and a flat hub. The E30 wheel register gives the 35 mm offset, 57.1 mm
centre bore and four bolts on a 100 mm circle. The [wheel pair](https://www.e30zone.net/e30wiki/images/f/f3/BOTTLETOP.jpg)
shows how the four smaller holes alternate with the bolt pockets.
The [front wheel of a 1986 325i](https://commons.wikimedia.org/wiki/File:1986_BMW_325i.jpg)
and BMW's archive photograph give two angles on the ribs and cap. The
15 mm setback from the rim to the face, pocket depths and rib profiles
are estimates. The chassis track sets the wheel centres in the game.

The [601 steel wheel](ifa_rim.sq) uses the 4 J × 13 drop centre and the
145 SR 13 tyre option from [page 64 of the handbook](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=65).
The [four-slot TW1 replacement](https://www.trabantwelt.de/Felge-Version-4-Schlitz-TW1-Trabant-601/21445)
provides the 33 mm offset and four studs on a 160 mm circle. The mounting
face sits 33 mm outboard of the rim centre. Four flats on the pressed
disc leave gaps against the barrel, midway between pairs of studs.
The [1986 saloon](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG)
has a black [bearing cap](https://www.trabantwelt.de/Radkappe-schwarz-IFA-fuer-Nabe-Kunststoff-Trabant-601/22152)
and [nut covers](https://www.trabantwelt.de/Radkappe-fuer-Radmutter-Kunststoff-IFA/20389).
Fitting both wheels in that photograph puts the cap about 26 mm proud
of the outer lip and the nuts about 8 mm behind it. The stamped profile,
110 mm centre opening and 153 mm valve radius are photo estimates.

Section 1.4 and the drum fitting instructions beside figure F 46 of the
601 repair manual specify 200 mm drums with slots permitted only at the
front. The [front and rear set](https://www.trabantwelt.de/Bremstrommel-Satz-vorn-hinten-TW1-Trabant-601/26245)
shows the two castings. The four openings are modelled through the front
wall, aligned with the studs. Their 4 mm height and 42° span are estimated
from the [loose front drum](https://www.trabantwelt.de/Bremstrommel-geschlitzt-Trabant-601/10035).
The race and replay rotate both drums with the wheels. Tyre contact still
uses the steering knuckle, which stays upright as the drum turns.

Each vent opens through the metal. Below a projected radius of 14 pixels
in a 720-line view, a second rotating mesh keeps those holes but leaves
out the valve, nuts and separate brakes. In the lower-cost renderer
opponents switch at 23 pixels. The player's wheels keep the full detail
through both chase views.

At close range each tyre has six rows of 68 tread blocks. The sides of
each block run into a continuous belt 7.2 mm below the running surface.
As the tyre flattens against the road, the open channels retain that
depth. Their position, chevron angle and pitch follow the same wheel
rotation as the wet tracks. These dimensions describe a game tyre.
The nominal width and unloaded radius still come from each car.

A wheel gains the cut tread when that depth projects to 1.65 pixels
(2.8 at lower cost). It keeps the same rim as the camera moves away.
A small difference between the thresholds for approaching and receding
keeps the detail steady over bumps.

Mirrors, puddles, headlamp shadows, sun shadows and distant cars use
that second wheel mesh as a group of four instances. Each instance
reads its own current and previous hub positions, rotation, camber and
tread deflection. Beyond 47 m from the player (23 m at lower cost), the
main view also uses the smaller body for rivals. It takes alternate
sections around the same wheel openings and samples the same roof,
pillars, screens, bumper returns and lamps. Both of the Trueno’s lamp
pockets follow the four planes in [recess.sq](recess.sq). Even the short
hinged assemblies have room to fold below the bonnet.

The screen pillars meet the roof along four short strips at each corner.
Each body has a different slope at the front and back of the roof.
[sideglass.sq](sideglass.sq) combines these estimated slopes with the
section through the corner. The roof and pillar use the same surface
normal there, so reflections cross the joint continuously at either
level of detail. The 601 uses its own rolled edge around the rear glass.
It follows the extractor pillar before turning under the gutter.

The small car keeps two bucket seats, cage, harness, helmet, steering
wheel and the driver's arms. They use the close model's joints, so the
hands follow the rim and the driver can look into the next turn. Each
screen retains the edge of the seal. The larger patches in the middle
of the glass share a smaller set of triangles.

[elements.ts](elements.ts) groups the indices for the glass, shell and
cabin in that order. The shadow passes draw the closed body up to the
cabin. A mirror first draws the shell and occupants, then blends the
near side of the glass, keeping the opaque scene's depth. The rear-view
camera reverses the winding of the panes. For wet-road reflections,
the virtual eye below the local road plane determines the angle to the
glass and lamp lenses.

Each of the six smaller bodies stays below 5,000 triangles, excluding
the four rotating wheels. The test in [test-drive.mjs](../../../scripts/test-drive.mjs)
pairs the directed edges of the closed skin at their exact exported
positions, including the lining and floor, then checks the roof height.
Both resolutions must clear the swept tyre at full suspension bump.
On the Escort, Trueno and BMW, and at the rear of the 601, the small
mesh turns the lip up into a second curve above the tyre. A triangle
fan closes the flat wall behind it. This keeps the lower edge of the
painted wing at the same height as on the detailed car.

The test projects rays at the working lights and checks the first visible face.
This catches grilles that hide correctly placed bulbs. At full lock the
rim can show beyond a wing in the reflection, and a beam can shine
through the gap between the tyre and the arch.

The caliper shapes and clearance around the hub are estimates. Braking
uses the tyre solver and a shared nominal brake bias.

The front knuckles follow the [steering linkage](#steering) for each car. Turning
about a steering axis with caster and inward inclination changes the
camber through a turn. In Factory class the 4A-GE Trueno uses the
[Toyota FR repair manual, FA-4](https://files.aeu86.org/manuals/AE86Manual.pdf#page=51)
figures of +20′ static camber, 3°40′ caster and 8°45′ inclination.
The BMW uses −40′ front and −2° rear camber, with the 10° inspection
values of 8°30′ caster and 13°52′ inclination. The early Golf uses
−35′ at the front, −1°40′ at the rear and 1°35′ caster, from the
79 kW and up column. The Trabant starts from the unladen angles in
_Reparaturhandbuch Trabant 601_,
p. 10. Its leaf springs carry each wheel towards the loaded angles in the
[P601 handbook, p. 64](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=65)
as the suspension compresses. The driver adds 75 kg at rest.

The Toyota and Escort share a rigid axle between their rear hubs.
The BMW and Trabant rear arms move independently. The Golf and Peugeot
have almost constant rear camber. The remaining alignment values, camber
gains and the Cup setting of −1.25° at the front are estimates.
Each tyre now uses that same geometry for camber thrust. At every
physics step, the four ground heights give the crossfall and grade
relative to the body. Projecting each wheel spindle onto that surface
normal gives its signed lean. A live axle can roll under the body
and still hold both tyres square to the road.

The contact solver approximates this thrust with a small change in
effective slip angle. A radian of lean corresponds to about 0.083 radians
of slip, assuming a camber stiffness of 0.8 times available grip per
radian and the initial slope of the gravel tyre curve. This is a tuning
estimate. Steering geometry stays mechanical. The effect fades near
rest, vanishes on a locked wheel and changes sign as the tyre
rolls backwards. The combined tyre force still has a single grip limit
during braking and acceleration.

The moulded markings and tread follow the chosen tyre size. The Trueno,
Golf and 205 run 185/60 R14, the BMW 195/65 R14, the Escort 165/80 R13 and
the Trabant 145/80 R13. The older high-profile sizes assume an 80% section.
Unloaded diameter comes from the rim and sidewall. The effective rolling
radius used for speed and gearing is separate. Contact load and lateral
force deform each visible tyre with a 14 ms response time. At 185 mm
section and 190 kPa the estimated vertical stiffness is about 200 N/mm.
Clay packs into the grooves on the verge and washes out in standing
water. Spin speeds up drainage.

[Brake heat](brakes.sq) follows the work of each hub after the clutch,
differential and brake assists settle on a wheel speed. The handbrake
takes up the rear wheels' rotational energy once. A locked skid then
heats the tyres while the pads stay still. The service brake accounts
for part of a step spent holding a wheel at rest.

The thermal model uses the [same dimensions](wheels.sq) as the visible
discs and drums. It estimates the heat capacity of the swept ring and
the rest of the iron separately. The iron takes 90% of the work, starting
at 12 °C. Heat passes between the two parts and leaves by airflow, radiation
and conduction to the hub. Water reaches the face of a disc but only the
outside of a drum. The model heats the intercepted spray to boiling before
spending energy on evaporation. In cool air, the [resulting mist](spray.sq)
escapes through the spokes. As the cloud slows down, each wisp stretches
along its separation from the next and becomes proportionately more
transparent. The spacing depends on the wheel and the air, so the wisps
keep their shape when the camera stops. A cold wheel still throws up its
usual spray.

The casting masses, cooling rates and compounds are estimates. Brake
torque starts to fall at 320 °C in Factory and 505 °C in Cup, returning
as the brakes cool. A recovery keeps the heat in each corner. Replay
jumps restore the same history.

[Tyre heat](thermal.sq) is calculated from longitudinal and lateral
forces acting at the relative velocity of the tread and the road. A
locked tyre still generates heat. A share of the existing rolling loss
goes into the casing. Two coupled heat balances account for conduction,
airflow, contact with gravel and cooling in standing water. The model
uses one average for the tread and one for the casing. It does not
track individual hot spots, wear or punctures.

At the start the skin is at 24 °C, the lining at 21 °C and the road
and air at 12 °C. With a fixed mass of gas at constant volume, absolute
pressure follows the lining temperature in kelvin. Pressure changes
deflection and how quickly grip drops on standing water. The estimated
wet gravel compound works best from 20 to 44 °C. All four tyres retain
their temperatures through a recovery and replay jumps.

The game uses the following cold pressures for a lightly loaded car.
These are simulation inputs. The Cup uses 180 kPa all round.

| Factory car | Front kPa | Rear kPa | Reference                                                                                                                                                                             |
| ----------- | --------: | -------: | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Trueno      |       190 |      190 | Estimate                                                                                                                                                                              |
| 325i        |       200 |      220 | Estimate                                                                                                                                                                              |
| Golf        |       200 |      180 | [Golf II GTI 8V label, 185/60 R14](https://www.longstonetyres.co.uk/media/wysiwyg/longstone/english-website/volkswagen/golf/1986-mk2-golf-gti-8v-tyre-pressures-and-fitment.webp)     |
| Escort      |       165 |      165 | Estimate from [Dunlop's 24 psi Mk I Mexico entry](https://www.longstonetyres.co.uk/media/wysiwyg/longstone/english-website/ford/escort/fitment/1965-78-dunlop-ford-escort-tyres.webp) |
| 205         |       193 |      200 | [1.6 GTI listing, 28 and 29 psi](https://www.longstonetyres.co.uk/classic-car-tyres/peugeot/205.html)                                                                                 |
| 601         |       140 |      140 | [1987 handbook, page 64](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=65)                                                                         |

The hub has 47 mm of upward travel. The tyre can compress another
33 mm. The bump stop limits hub travel even when the tread springs
back. Each opening allows for the swept shoulder of the wider of the
two tyre meshes and the outside diameter at full extension. The door
lining, floor and mudguard mount follow the same opening.

The painted front and rear aprons turn in under the car. The panels
behind them use a rough protective coating, so the floor stays dark
in a low rear view. Both meshes close against the same painted edge.
The tests check the seam and the distance from each axle to the coated
panels against the outer radius of the tyre.

Each tyre casts a contact shadow along its own steering direction. Its
footprint follows the bottom of the tilted tread, the loaded radius and
the sideways flex of the belt. The shadow widens and softens when the suspension lifts a wheel.
The floor pan uses the same approximation of how much sky a rectangle
blocks at a given height above the gravel.

[undertray.sq](undertray.sq) rolls the floor from the lower rail to the
inside of the painted sill. The carpet is 12 mm thick and ends at the
264 mm foot surface. The arms meet the rails at a different width on
each chassis. The sump guard, straps and ribs are rally additions for
both classes. The test projects a tyre enlarged by 4 mm radially and
24 mm on each side at 45 degrees of steering. The edge of the guard
must clear this projection by 12 mm at every height. The tightest
inside angle among these six steering racks is 44.45 degrees on the
Escort.

The four rubber mud flaps bend under the local air speed, fore-and-aft
acceleration and the spray thrown off each loaded tyre. The lower 145 mm
of each strip curls on a circular arc below a bolted clamp. Hard suspension
compression can push the lip back. A damped spring returns it towards the
moulded curve. Shadows and wet-road reflections follow the same bend.
Stiffness, inertia, drag and spray forces are estimates.
The flaps have no effect on grip or lap times.

Each side picks up mud according to the slip and surface under its two
tyres. Recovery retains that dirt. [pictures.sq](pictures.sq) builds a
tile of grazing impacts and smaller droplets torn from each clump.
As the film builds up, each group appears together. Its colour, relief
and arrival threshold are filtered with its coverage. The pattern wraps
from the doors around the boot and across the bumper inserts, lights and
plates. Deposits attenuate both the tail and brake filaments. This
approximates spray exposure without tracking every particle after it
has landed.

The models are
built from dimensions and profiles in Squid. No manufacturer CAD, telemetry,
dyno curves or factory handling validation was available.

[motion.sq](motion.sq) advances four wheel contacts in small time steps.
A display frame can span up to three 50 ms simulation intervals. The
blades, wheels, cameras and wheel spray advance together through each
interval. A longer stall slows the race so that the car cannot get too
far ahead of the driver. Each tyre combines longitudinal slip and slip angle
under a shared grip limit. The solver uses a wheel inertia of 0.94 kg m².
It finds the end-of-step slip that balances the applied drive and brake
torques with the tyre's reaction torque. The same contact force accelerates
the car. At zero spin, the brake can hold against that contact up to its
available torque. A lifted tyre keeps turning but exerts no road force.

The clutch solver applies opposite torques at the crank and gearbox.
It matches the input shaft to the engine when the plates have enough
grip and lets them slip under load. It estimates the change in each
wheel's speed for another Nm of torque and uses that to converge. An
estimated 86% of input power reaches the driven axle in forward gears
and 77% in reverse. The one-way coupling in the 601 cannot drive the
crank from the road in fourth.

The driver operates the clutch in both shift modes, lifts on upshifts and
blips on downshifts to bring the crank up to speed. The pedal bar shows
driver input. Engine audio, exhaust and fuel flow respond to the throttle
after those adjustments, traction control and the rev limiter.

Spring compression, damping, wheel speed and torque react to the same
surface. [circuit.sq](circuit.sq) samples the course, banking, pace notes and
the main puddles. [land.sq](land.sq) builds a road mesh from that profile.
Surface grip and the wheel wake change through the ruts, puddles and turf.
[spray.sq](spray.sq) throws stones, soil and water from each loaded wheel.
They land on the road profile, while dust and mist slow in the air.
Fine gravel, ripples and the individual stones are visual details.

[Leaves](fallen.sq) fall from the roadside cherry trees and lift behind
the rear tyres. The rate follows the patches of leaf litter, with fewer
coming loose on wet ground. Each [curled blade](shaders/fallen.vert) has
its own drag, flutter and previous pose. A separate seed keeps the sequence
of stones and water drops independent of the leaf motion.

The leaves sweep against the moving car panels. One can glance off a
bonnet, stick to the windscreen, then blow over the roof onto a following
car. On glass, airflow, gravity and the driver's braking and cornering
act against the wet contact line. Water soaking underneath weakens that
hold. Each wiper can press the leaf along the glass until it lifts.
A moving ellipse displaces beads along the edge, preserving their water
and silt. As with other impacts, only the player's windscreen carries
individual beads. The other cars still catch and shed leaves.

Exhaust starts at the moving tailpipes. At idle the cylinder count, firing cycle
and rpm set the pulse rate. Close pulses merge at higher rpm. The
Trabant burns premixed oil and leaves a longer blue-grey trail in the
cold air. Plume density and pipe dimensions are visual estimates.

[Car contacts](motion.sq) use a horizontal eight-sided outline for each
body. Its centre sits between the axles, offset from the mass centre.
The solver finds the shallowest penetration and applies impulses at the
overlap of the facing panels. The impact depends on closing speed, yaw,
mass including the driver, and the distance from each centre of mass.
Sliding friction, the 14 cm corner cuts and restitution are estimates.
The collision outline stays rigid and ignores mirrors and vertical
separation.

[Panel damage](dents.sq) uses the normal energy lost in that contact.
A brush can leave a paint mark without a dent. A harder impact shortens
the bumper mounts or creases a door or wing around the point of contact.
The [vertex shader](shaders/solid.vert) bends the highlights, shadow and
reflection with the panel, leaving the glass and tyre openings clear.
The exhaust follows the tailpipe. The folds survive recovery and play
back with the run. Returning to the garage repairs the car. These are
cosmetic estimates, including the shallower set of the Trabant's resin
skins. They leave the handling and the scoring rules unchanged.

[Roadside contacts](motion.sq) compare this outline with the actual
line segments between posts. A second edge can touch at a bend. The
solver uses the point of contact for both yaw and sliding friction,
including after a rival shoves the car sideways. Steel rails on the
outsides of fast bends give a more elastic hit than the open bank.
The open bank uses a continuous soft boundary at the post line.
Individual trees, posts, people and logs are scenery.

Impacts pan towards the contact point. Frictional work against steel
drives a sustained scraping sound and two cosmetic streaks at the
height of the rail. Each side keeps separate marks on the door and
the two corners, even after recovery. A fast scrape can throw a few
briefly glowing fragments from the point of contact. The Trabant's outer
panels show brown composite under the paint and produce no sparks.
Starting a new race restores the finish.

The opponents steer, brake and accelerate through the same tyre model.
They choose a passing side, hold it while the cars overlap, and reduce
their corner speed to leave a lane free. In line, they balance the gap
between the bumpers, closing speed and the other driver's braking.
They ease back onto the throttle as a passing lane opens. Driver pace
targets differ. The race has no catch-up boost or scripted finish.

The centre and driver-side mirrors use different parts of a single
rear-facing HDR view. This view turns with the body even while the driver
looks into a corner. It uses simplified cars and trees, and omits the
particle spray. Lamp glow spreads across the mirror before tone mapping.

## Materials

[plants.sq](plants.sq) builds firs, wild cherries, grass clumps,
arching ferns and broadleaf shrubs. A fir bough has a crooked leader with
15 forks. Squid places three kinds of photographed needle shoots along
the twigs. The cherry grows uneven forks and short sprays of leaves.
At startup the renderer builds a pair of textures for each species.
One records colour. The other records slope across and along the
branch, plus an estimate of transmitted light. [twig.frag](shaders/twig.frag)
curls individual leaves about their midribs. Both textures use the same
coverage so opposing folds average out as the leaves recede.

The [surface shader](shaders/surface.frag) rotates those slopes with the
windblown branch. The opacity thresholds follow the measured coverage
of each spray through the mip chain, about 24% for the needles and 27%
for the cherry. This keeps small gaps open against a bright sky.

Each near fir carries 21 whorls, 27 intermediate shoots and a tuft of
three shoots at the top. The arched bough and both side sprays share a
growth code, so their angle, reach and sag vary together from tree to
tree. Each cherry fork supports smaller branches with fans of leaves
attached along the wood. Their tips flex farther than the trunk in wind.

At full resolution a 1280 × 1920 texture holds six fir crowns and three
wild cherries. Tall trees with shaded lower branches and shorter trees
growing in open ground keep their distinctive outlines in the distance.
The same growth parameters shape the near and far trees. Between 78% and
100% of the detail range a shared coverage mask blends the near branches
into the distant tree images.

The ground cover, logs and rocks follow the banks in
[land.sq](land.sq). Each road section has its own patches, so smaller
details can drop out with distance. [frustum.ts](frustum.ts) tests the
actual six clip planes for each shadow, mirror and view. It keeps whole
cars, offsets for moving spectators and full plant sizes through the
distance fade. The tallest brush and outcrops still shape the skyline
up to 148 and 96 metres away, respectively. In clearings, low shrubs
follow the actual triangles at the lip of the valley floor. The nearest
and outermost plants are interleaved so the smaller preset keeps both.

The game serves local WebP textures prepared from [CC0 Poly Haven
assets](https://polyhaven.com/license). Each ground or bark relief map packs
the X and Y tangent-space normals with ambient occlusion or, for the wild
cherries, bark luminance. Plant maps combine
the diffuse and alpha sheets. The four fabric and leather height fields
are in a single atlas with 16 pixels of wrapped padding on each side.
The meshes, layout, paint schemes and course
were made for this example.

- [Kloppenheim 07 (Pure Sky)](https://polyhaven.com/a/kloppenheim_07_puresky), Greg Zaal and Jarod Guest
- [Forest Ground 04](https://polyhaven.com/a/forest_ground_04), Rob Tuytel and Rico Cilliers
- [Mud Forest](https://polyhaven.com/a/mud_forest), eye-candy.xyz
- [Pine Bark](https://polyhaven.com/a/pine_bark), Dimitrios Savva
- [Sakura Bark](https://polyhaven.com/a/sakura_bark), Charlotte Baglioni
- [Mossy Rock](https://polyhaven.com/a/mossy_rock), Rob Tuytel
- [Fir Tree 01](https://polyhaven.com/a/fir_tree_01), [Fern 02](https://polyhaven.com/a/fern_02) and [Grass Medium 01](https://polyhaven.com/a/grass_medium_01), Rob Tuytel and Rico Cilliers
- [Scuba Suede](https://polyhaven.com/a/scuba_suede) and [Cotton Jersey](https://polyhaven.com/a/cotton_jersey), colormass and Rico Cilliers
- [Leather Red 02](https://polyhaven.com/a/leather_red_02) and [Leather White](https://polyhaven.com/a/leather_white), Rob Tuytel
- [Small Tree 02](https://polyhaven.com/a/tree_small_02) and [Shrub 01](https://polyhaven.com/a/shrub_01), Rico Cilliers

[hud.sq](hud.sq) lays out timing, pace calls and the chase display.
The display and dial numerals use a signed distance field generated from
[Barlow Condensed Bold](https://github.com/google/fonts/tree/main/ofl/barlowcondensed)
by the Barlow Project authors under the [SIL Open Font License](Barlow-OFL.txt).
The atlas uses 8 by 8 cells for ASCII 32–95, each 128 pixels square, with
a cap height of 88 and a distance range of 10 pixels on either side.
[pictures.sq](pictures.sq) draws the segmented lettering for the trip computer
and the car badges. The badge atlas stores both stroke distance and
ink coverage. The paint shader uses distance for close shots, then filters
coverage across the pixel footprint for oblique or distant lettering.

## Light in the valley

The sky map stores the top half of a 4K HDR panorama, reduced to
2048 × 512 pixels. The RGB channels encode `log2(1 + radiance) / 4`
relative to median luminance. The shader lines the break in the clouds
up with the sun. The same cube map feeds the lighting, fog and reflections.
The moving showers also filter this light. Cloud cover colours the sky,
attenuates the direct sun and thickens the valley mist. On the full
renderer each patch of ground samples cover at its world position, so
a sunny corner can be visible beyond a dark straight. The cheaper path
uses the current car's reading throughout. Headlamps and signals have
their own light sources.

The camera meters 96 patches of the scene before the glow spreads
back over the picture. The average is in stops. Patches near the road
carry more weight, with a limit on how far a lamp or a bright reflection
can move the reading. The exposure can rise 2.52 stops under the canopy.
A two-stop change takes about 0.74 seconds to settle 90 percent of the
way towards bright light and 1.44 seconds towards shade. These are game
settings. [The meter](shaders/meter.frag) integrates the response over
each frame and stores the result at full precision. A cut or a still
photograph uses the new reading immediately. Photo compensation applies
on top of this setting.

The scene, mirrors and dashboard share the same meter. A custom curve
between the colour transforms from Stephen Hill’s ACES fit keeps the
deepest shadows black and softens highlights on the wet road.

Clouds overhead brighten towards the zenith. The reflected forest
uses the same horizon haze and sun shadow maps as the main view.
[frustum.ts](frustum.ts) translates the sun projection from the camera
to the car before either mirror or paint reads it. The reflected bank
includes shrubs and boulders out to 34 metres and ferns out to 18.
The 128-pixel cube keeps only the nearest 18 metres of shrubs.
Both versions use flat tree crowns, one shadow lookup per lit surface
and simplified beams on the road.

The glossy panels and glass also reflect a local view of the road,
trees and rivals. Each face of the cube records where the car and its
competitors were when that face was drawn. The spare channel holds
inverse distance, positive for scenery, negative for vehicles and zero
for sky. [The shader](shaders/probe.glsl) starts each reflection at
the point on the bonnet, paint or glass. The four tyre contacts give
it a local plane for nearby gravel. For the forest it refines the
direction twice using the distance to the trees.

When the ray meets the approximate shape of a rival, it takes that
point back to the rival's pose at capture and checks the distance to
the rendered body. This keeps the door, lamps and windows moving
together during a pass even as the renderer updates one or two faces
at a time. A camera cut refreshes all six faces. Hidden surfaces and
the changing silhouette of the rival still limit the approximation.

The [lighting pass](shaders/light.vert) also measures the diffuse
light reaching the paint. It divides each face of the reflection cube
into sixteen patches and weights them by their solid angles. Nine
spherical harmonic coefficients per colour describe the light for
any panel normal. Between two adjacent patches, a nearby silhouette
moves across more of the sky than one farther away. The difference in
radiance across that edge and its estimated range give a first-order
correction for distance from the probe. An edge shared by two faces
gets half weight in each.

The vertex shader does this work on the three vertices of a single
triangle covering the view. Each painted pixel evaluates the resulting
polynomials using its normal and position. The correction fades with
distance from the player's car and is limited to 36 percent either
way. The lighter renderer keeps the six face averages.

The mountain mesh runs under the near tiles to close the valley in long
downhill views. The valley floor uses 128 rays. A fan of triangles
joins it to 768 rays around the skyline. The rings stay close together
where most of the cliffs rise, between 1.4 and 5 km from the centre.
Twelve sectors share positions and normals along their edges. Each
camera culls them independently.

Two wind-driven layers of cloud cross the high ridges. The view and
reflections pick up the sky colour in the direction of each ray.
The longer its path through the cloud, the less rock shows through.
Fog attenuation uses the depth of each pixel and the range
of each airborne particle. At half resolution, rays sample the height
and the shadow cast by the hills at the same six-metre grid corners.
A shallow layer of mist follows the valleys and drifts with the rain.
Each step adds scattered light and attenuates what lies behind it.
The lighting pass uses distances from the sky visibility buffer to
combine nine neighbouring rays at the full resolution of the scene.
This keeps a shaft in the woods from shining through a nearby car.

The half-resolution [visibility pass](shaders/ao.frag) keeps distances in
metres. A second estimate near the camera picks up the shallow shadows
cast by badges, seals and headlamp rims. It measures the horizon in six
directions at two radii. Comparing opposite rays keeps a sloping but
flat panel clear, even where water changes the shading normal. The
[lighting pass](shaders/light.frag) weights these samples by depth and
position to keep the shadow on the panel below the trim. Slower devices
use the five broad samples alone.

Four breaks in the tree cover mark the shore, two ridges and the logging
cut. The three sun shadow maps blend by distance as well
as coverage. A narrow strip of taller trees farther uphill can cast long
shadows into the closest map even when their trunks are out of frame.
[grove.sq](grove.sq) assigns the distant trees to 160 m squares once.
For the close views it bounds small groups in planting order so the
camera can skip a whole stand without missing an uphill shadow.

Near the road each fir grows fluted roots, forked dead branches and
snapped limbs. The lower bole takes on damp lichen. [plants.sq](plants.sq)
keeps this detail separate from the crown. Each instance shares the
orientation, lean and wind of its trunk. Coverage fades from 13.5 to
17 metres in the main view and the first sun shadow map. Lighter
devices use 8.5 to 11 metres and keep the simpler shadow.

[bank.sq](bank.sq) builds eleven small viewing areas. Their banks stay
clear of trees, rocks and stacks of timber. Boots and stakes rest on
the actual triangles of the road strip. Waving arms and the sagging
tape use the same poses in the shadows, the mirrors and the main view.

The [lamp shader](shaders/lamps.glsl) follows the viewer's ray
through the pressed glass and back off a paraboloid towards the bulb.
The prism pitch changes across the lens. The shield sits in front of
the filament and appears to move against the reflector as the car passes.
The round units take cues from the stepped H4 pattern in figure 56
of the 601 handbook, including the raised lettering on the Trabant.
The internal dimensions and optics are estimates.

Most rear lenses have an acrylic cover with crossed rows of prisms
on the inside. Rain refracts the light before it reaches the cover.
The same solver traces the silvered cups behind the lens, including
the two cups in each long red panel on the Toyota, BMW and Golf.
A short filament and its reflection move against the grid as the
view changes. The stop filament sits a little higher inside the bulb.
The 601 has separate running and brake bulbs. Its curved lens has
vertical flutes that narrow towards the screw at the top. The model
uses an estimated 30 flutes around the half cylinder. The same angle
around the cap identifies each flute across all three bulb positions.
The distant appearance uses an average of the resolved flutes at
96 viewing directions. At long range the filament image spreads over
the area of the pixel, preserving its energy.

The distant view uses the average light from a patch of prisms at the
current viewing angle. The rim still absorbs some light, even when
the whole lens only spans a few pixels. The two rectangular reversing
lights on the Toyota have a finer pattern than the red panel.

Individual flutes disappear at a distance. Before they become too
fine to resolve, the shader blends into the angular average of the
detailed reflector. The fit uses different falloffs for round and
rectangular units. The bowl and the moving bright spot are each
normalised to preserve mean intensity. The [lighting pass](shaders/light.frag)
adds reflections of the forest and work lamps to the wet glass over
the headlights and rear lamps.

[Lamp origins](view.ts) combine the spacing and height in
[body.sq](body.sq) with the outer lens surfaces [measured from the
mesh](elements.ts). An uneven front impact turns the beams and their
shadow cameras toward the compressed side. [light.frag](shaders/light.frag)
uses the distance from a wet surface's reflection ray to each bulb to
spread its reflection across rough gravel. The two headlamps have
separate directions and highlights, even when a panel has twisted.
The wide beams and the bright centres overlap progressively with
distance. Normalising each pair by its overlap on the lamp axes keeps
the far field from doubling in brightness. The light tapers to zero
before the shadow tile ends, including under the front bumper where
the gravel is closest. Each brake lamp lights the
road and nearby panels according to their orientation and its emission
angle. Five depth samples across a lens control how much of its halo
is visible around an obstruction.

The 601's frame packet identifies the brighter of its two red bulbs.
For the [light pass](shaders/light.frag), [cabin](shaders/bounce.frag)
and [halos](shaders/lamp.vert), both bulb centres come from the front
faces of the two cups on the car mesh. Each follows the deformation
of its own part of the rear wing. The upper lamp stays lit as the
lower one heats up. The wider [shaft in mist](shaders/beam.vert) follows
the light-weighted centre of the two bulbs.

Each driver carries the temperature of the stop and reversing filaments
through the tyre steps. The brake switch and reverse gear heat them
independently. Resistance increases as the filament warms, with heat lost
through the leads, gas and radiation. A Wien approximation at 635 and
555 nm gives red and white output. The 2700 K working temperature,
0.145 s heat capacity divided by rated power per unit temperature rise,
and loss split are estimates. From cold the stop lamp reaches roughly
half output after 100 ms. A second tap can light it faster.

The clear reversing lenses use their own positions, dimensions and
distance to the dented panels. The two-door Escort has two clear
108 × 52 mm lenses above the rear bumper. The 601 has separate white and red
housings above it, following this
[rear view of a 601 S](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_back_view.jpg).
Its [handbook lists a 12 V, 21 W reversing lamp](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=65).
The red fog lamp stays off. The other four cars have paired white lenses
in the rear clusters. Their spill, reflections, spray and halos follow
the actual lamps.

The fourth layer of the shadow texture holds the six headlamp views.
Each projects from 72 cm behind its own bumper at the height of its
lamps. The light cones, shadow views, glints on the bulbs and lighting
of the spray roll with the body on its suspension. The player's beam
uses the lower half. Five smaller tiles above it cover the opponents.
A car casts into the other beams. It never obstructs its own. Wet
reflections, spray and falling raindrops all test this layer. In the
lighter renderer only cars cast into an opponent's tile. Distant shadows
fade between 56 and 73 metres.

The chevrons and split boards return headlight illumination towards
its source. Each lamp contributes separately. A narrow bright lobe and
a broader falloff approximate retroreflective sheeting. The return
weakens as the camera moves away from the lamp axis and as the beam
grazes the board. The start lights and work lamps have their own light
sources.

The [roadside posts](marker.sq) stand a metre high. The moulded cap and
black sleeve slope towards the carriageway. Both faces have a reflector
perpendicular to the road. They show red on the driver's right and ivory
on the left in either direction. [marker.glsl](shaders/marker.glsl)
refracts the view through 1.2 mm of acrylic into pairs of triangular
cube corners. A ray returns only if it hits all three silvered facets
before crossing the entrance plane again.

In coordinates along the three facet normals, scale the plane so that
the three position components sum to one. For a direction `d` into the
reflector, the distance travelled on a successful return is `2 / sum(d)`.
Each entry component must therefore lie below `2 d[i] / sum(d)`. At a
distance the shader integrates that area by subtracting the three excluded
corners of the triangle and adding any overlap. Straight on, two thirds
of the opening returns light. This idealisation omits absorption, wear
inside the prisms and the finite thickness of the silvering.

Two tripod lights share the last half-row. [trackside.sq](trackside.sq)
supplies the centres of their reflector bars and the spot on the road
between them. Their warm and cool beams illuminate the inspection area.
Chrome, wet panels and car windows reflect the lights. Each view clips
its contribution against the actual cars and rails, including in the
mist. Beyond 72 metres the renderer skips both views.

[beam.vert](shaders/beam.vert) projects the lamp pairs and two work lights.
It clips each light volume at the camera before sizing its rectangle.
[beam.frag](shaders/beam.frag) clips the viewing ray at the sides of
that volume and at opaque surfaces. It adds the scattered light to the
sun shafts without changing background opacity.

The headlamps use the same dipped cutoff, wide fan, bright centres and
range on the ground and in the fog. Each lens scatters at its own angle
to the eye. A Henyey–Greenstein phase function with an isotropic
component approximates wet air. The drifting banks of mist in the sun
pass also change how strongly the lamps scatter. Both the outward and
return paths lose light. Visibility still comes from each car's shadow map.

The full pass moves eleven samples towards the bright end of the beam.
From the cockpit it also eases the samples towards the far end of the
visible interval. The light pass on slower devices distributes five
samples according to an approximate inverse square falloff. In both
cases the length represented by each sample changes with its spacing.

In the cockpit, [aperture.ts](aperture.ts) splits each car's window mesh
into patches, preserving the total area and centre of each pane. The
[cabin lighting pass](shaders/bounce.frag) samples the current surroundings
through those patches. A wider patch or a nearer pane receives a larger
share of the light. The sun, work lights and other cars' lamps shine
through the [window openings](shaders/aperture.glsl), including the small
quarter lights on the Golf. Fourteen LEDs on the dash contribute the same
colours that the driver sees on the countdown and at each shift point.

The pass stores the total light and its first directional moment for
each colour on a 24 × 16 × 16 grid inside the car, or 12 × 8 × 8 at
reduced detail. The [lighting shader](shaders/lattice.glsl) interpolates
between eight neighbouring points and uses the surface normal to shade
the gloves, wheel and trim as they move through that light.

From outside, the same grid lights the player's helmet, suit, harness,
seats and footwell through the windows. The [exterior pass](shaders/light.frag)
keeps the lamps' glints on the visor and buckles and accounts for their
diffuse light just once. It lifts the midtones to compensate for the glass.
Between six and eleven metres from the player, the driver blends back
into the surrounding light. More distant shots skip the grid altogether.
All three colours share a single array texture to fit WebGL 2's minimum
of sixteen texture units per fragment shader.

The cockpit has a separate depth atlas in millimetres. One square
maps the sun through the cabin, while the other two squares form
the driver's view for short-range contact shadows. The analogue dials have
their own curved covers above the printed scales. The four trip drums
measure course progress from the start line in kilometres, with two light
drums showing tenths and hundredths.

### Driver instruments

The [instrument layouts](cluster.sq) take cues from the road cars. The gear
indicator, shift lights, roll cage and trip computer are rally additions.
The early Japanese GT Apex gets a fluorescent digital speedometer, a curved
0–8000 rpm band and vertical fuel and temperature gauges. See Toyota's
[cockpit spread and display detail on pages 12–13 and 22](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=22).

The 601 uses a single 120 km/h speedometer beside the separate bank of
economy lights. [Figures 2, 19 and 22 in the 1987 handbook](https://trabantclub.ch/index_htm_files/Trabant_P601_Bedienungsanleitung.pdf#page=19)
show the instruments, indicator colours and reserve lamp. The lamp comes
on at an estimated four litres left in its 26-litre tank. The seven light
thresholds are tuned to the fuel flow of the simulated P65/66.

The [BMW instruments](https://www.e30zone.net/e30wiki/index.php/Instruments)
include an econometer below the rev counter, the early 55-litre fuel
gauge and an expanded section for normal coolant temperatures. The Golf's
green multifunction display times the lap. The Escort has a six-dial
cluster with battery, fuel, oil pressure and coolant temperature as
described by the RS Owners Club. The 205 uses the four small gauges
and the 0–80 rev scale in hundreds of rpm from the cockpit spread in
the 1985 brochure. The brake reminder and STOP warning are separate.
Scale markings are simplified for legibility through the steering wheel.

[gauges.sq](gauges.sq) estimates fuel flow from the torque curve, engine
speed, throttle, gear changes and fuel cut. The tank starts at 72%.
For the water-cooled engines, a thermostat, fan and road speed influence
cooling. Oil temperature follows more slowly and pressure rises with
pump speed to a relief limit. The models start warm and keep their state
through recovery. They drive the instruments only. The heat capacities,
fuel consumption rates, pump curve and gauge calibrations are estimates.

## Reflections in the ruts

Each car within 36 metres can appear in the water, including the
player's own car in the chase view. [view.ts](view.ts) estimates the
banking and grade from the diagonals between the four wheel hubs. It
reflects the camera in that plane and fits the car into one of six
rectangles in a shared colour and depth texture. The smaller model
includes the floor, axle details, exhaust and mud flaps. On rear-drive
cars the shaft and differential are visible from below. Their shapes and
positions are illustrative.

The lighting pass follows the reflection ray at each wet pixel. It first
samples the near side of the car, then uses the depth of the visible panel
or tyre to correct the projection through a wave. It blends the two nearest
reflections where their edges overlap. Screen-space reflections on the rest
of the scene use the motion of the object at the hit point.

[The renderer](elements.ts) measures the luminous width and height in
each car's own headlight and tail light meshes. A reflected beam spreads
with surface slope. At a grazing angle the same slope change moves the
ray much less across the road than along it. Two ranges of slopes model
the lens in smoother water and the longer streak from wet stones and the
edges of a rut. These lobes approximate a distribution of water normals.
The waves and tyre wakes also bend the central ray itself.

## Tyre wakes

All four wheels leave [prints](imprint.sq) in the gravel. They share the
68-block pattern on the rubber, including the direction of each shoulder.
Each wheel keeps a count of complete turns alongside its angle so that a
fast wheel can roll through a whole revolution between samples. A locked
wheel drags the same blocks. Load and pressure estimate the length of the
contact patch. Slip over that distance smears the pattern into a skid.

The [road shader](shaders/skid.frag) darkens the compacted soil and tilts
its surface normals along the grooves and raised edges. This affects the
headlight reflections. It leaves the collision surface unchanged. Wet
tracks retain more of the ripples beneath them. A sliding window stores
up to 768 contacts shared by the field.

Each loaded tyre traces a segment between successive road contacts. Width,
wheel load, speed and standing water determine the impulse. The GPU spreads
it across the tread and banks displaced water on both sides. A damped
shallow-water wave equation carries that disturbance into the reflections
of nearby puddles. Its reference depth of 29 mm models a flooded rut.
The field covers 32 metres around the camera, shifts by whole texels as
the car moves and advances in steps no longer than 50 ms. This keeps
the waves fixed to the road as the view changes. The smaller graphics
preset uses 256 cells per side in place of 512.

As a tyre enters a flooded rut, the [outside edge](spray.sq) also throws
a thin fan of water. Samples at most 23 cm apart follow the tread. Each
[strip](shaders/sheet.vert) rises and curls outwards under gravity and
linear drag. Broad swirls vary the launch speed along the track. Smaller
[eddies](shaders/sheet.frag) stretch the foam into streaks as the sheet
thins, tearing the upper rim over 190 ms. Tyre width, wheel load,
speed, slip and water coverage control the shape. These empirical jets
approximate spray and do not feed a fluid pressure back into the chassis.

Fine [tyre spray](aerosol.sq) hangs in the air behind each wheel. Load,
sliding speed and tread speed control how much of the surface water and
the film on the rubber become airborne. The atomised fraction and the
effective droplet radius (42 to 68 micrometres) are estimates. This
visual model reads the tyre state without changing the car's grip.

Each contact emits at 26 Hz. Drag slows the water and the cloud widens.
Dividing by its growing volume preserves the total light scattered until
the droplets disperse. The [shader](shaders/aerosol.frag) integrates a
smooth density profile along each ray up to the nearest opaque surface.
Half-metre depth bands put the distant spray behind the near spray. A
following car lights up the trail ahead, while a brake lamp casts a
red tint on the droplets just behind it.

At close range the full renderer resolves each young wheel plume into
eight additional [grains and beads](shaders/puff.vert). The simulation
records the outboard bearing at release and the elapsed flight time.
The vertex shader estimates the starting point from the slowing plume,
then integrates each grain's launch velocity, drag and gravity in world
space. Water slows more quickly than grit. The samples stay fixed across
camera changes and countersteer. They fade into the unresolved spray
over 11–20 m. These flecks share a draw with the plume and add no
collision bodies. The low-cost renderer draws the plume alone.

Large [clods and stones](shaders/gravel.vert) tumble next to the wheels.
Each piece deforms an icosahedron, carries its own local texture and writes
depth, material and motion into the same buffers as the car. Motion uses the
previous displayed pose even when several physics steps fit into a frame.
Small projected pieces fade into the filtered spray. [On impact](spray.sq),
two slopes sampled across an 8 cm patch give the surface normal. The normal
restitution factors are 0.20 for earth and 0.41 for flint. Friction limits
the loss of tangential speed on a glancing strike.

The cars load one per batch. [deflect.sq](deflect.sq) builds a bounding
volume hierarchy over that car's full shell and glazing triangles.
The dashboard, occupants, rolling wheels, moving flaps and wipers stay
out of this rigid mesh. It uses the undeformed panels. The damage to
the rendered body does not alter this collision surface.

Each airborne chip, lump of soil and large water drop sweeps a sphere
along a short segment in the moving car's frame. The first face, edge
or corner it reaches supplies the contact normal. Drops and clods
break up on contact. A stone can bounce, using the velocity of the
hit point including rotation of the car. The solver spends the rest
of the step on the reflected trajectory and tests again. A stone with
too little energy to climb one radius, or with four contacts in the
same step, settles out of the active spray.

On the bodywork, [splatter.sq](splatter.sq) keeps up to 40 recent
marks per car. They follow the panel through turns and dents. The
speed towards the panel sets the footprint size. The component along
it sets the streak direction. Water spreads further than mud and
drains quickly. A patch of soil can last for tens of seconds, with
rain accelerating its loss. An intense burst can displace an older
or smaller spot.

The [surface shader](shaders/splatter.glsl) limits a mark to a shallow
region around the contact plane, facing the same way. On steep surfaces
the leading bead draws a trail downhill. The wet film bends the view
of the prisms inside the headlamps, indicators and tail lamps. This
uses an estimated depth and the difference between rays through the
flat and wet surfaces at a water refractive index of 1.333.

Smaller waves come from raindrops. The impact point changes with every
drop. The crests fade when the projected width of a pixel is too large
to resolve them. In flight, [larger drops](shaders/puff.frag) reflect and
refract the local environment map through two spherical interfaces using
a water refractive index of 1.333. The sunlight on each drop depends on
the shadow at its centre.

[Falling rain](shaders/fall.vert) travels through two overlapping volumes
in world space. Estimated terminal speed varies with diameter, from
roughly 3.6 to 8.1 m/s. The renderer projects each drop through six
milliseconds of camera and wind motion, lights it with the sky, shadows
and nearby cars, then checks the scene depth along the streak. This
happens after temporal filtering so a drop cannot leave a ghost on the
car behind it. The streaks, pool rings and water deposited on glass are
separate samples of the same shower. Three drifting wave patterns describe
rainfall across the valley. Each car samples them from its position and
the simulation clock, including on the second lap and in replay. In a
downpour there are more streaks, rings and beads, the roof resonates
more often and the steady patter gets louder. Standing water on this
already saturated road stays in the same hollows.

[Throughfall](throughfall.sq) is the larger water that collects on
branches. At planting, the game samples the ends of the longest shoots in
16 directions around each fir and cherry. The positions use the same
growth, lean and wind equations as the close tree mesh. It keeps tips
that can drip onto the road and shoulders. The moving shower controls
the chance and size of each group. This is a separate estimate of water
draining from saturated foliage. It does not model storage on each leaf
or subtract intercepted water from the background shower.

Each group has a release time on the stage clock. Drops inherit the
tip's motion. The vertical path solves quadratic drag with a terminal
speed set by diameter. Horizontal drag uses the vertical speed as an
approximation to airspeed. The game reconstructs both ends of each arc
near the player, even if the tree was out of view at release. A sweep
against the moving bodywork finds the first struck panel. That drop
then leaves the air. On the windscreen it makes the same crown, beads
and trails as tyre spray. The following drops can still hit further
along the car or fall behind it onto the road.

## Wet glass and sound

[rain.sq](rain.sq) measures droplets in millimetres on each tapered
windscreen. The area controls the amount of rain caught. Small beads stay
pinned while larger ones run under gravity, lateral load and airflow.
Each bead is a spherical cap with a height limit of 1.9 mm. Its volume
sets the mass. The solver projects gravity and the car's accelerations onto
the glass and estimates local pressure from speed, sideslip and rake.
It balances the force on the cap against retention at its wetted edge,
using 72 mN/m surface tension. Contact angle, air speed at the surface
and drag are approximations. The middle of each step is sampled before
integrating velocity, position and the fading trail. Merging weights the
motion and mud by volume, with a 7.2 mm limit on footprint radius.
Each 16 mm cell indexes every bead inside it. A growing drop checks
neighbouring cells until it stops touching other drops.

Rainfall accumulates continuously. Each drop has its own arrival
threshold within that total. The solver interpolates the instant of
impact within the step and only moves a new drop for the remaining
time. Spray from the tyres uses the instant the water actually crossed
the moving screen. A mist cloud emitted partway through a frame can
only meet the glass after emission.

On contact, impact speed normal to the screen determines how far the
water spreads. The incoming diameter and Weber number give an estimated
maximum radius, with tangential velocity displacing the crest along the
glass. The [broken rim](shaders/impact.frag) distorts the scene until the
water retracts or the wiper reaches it. The smaller drops thrown off a
raindrop come from its volume. The transient sheet is a visual approximation.

Each clod and water parcel from the tyres brings its collision radius,
closing speed and slip along the moving pane. The slip steers the splash
and the beads that break off it. The spread estimate follows
[Laan et al.](https://doi.org/10.1103/PhysRevApplied.2.044018), using the
Reynolds and Weber numbers for the normal impact. Water spreads further
than thick mud. The viscosity of the mud, the retained film thickness
and the equivalent water load of a mist cloud or leaf are game estimates.
The portion that sticks to the pane is divided between a central bead
and pairs of equal volume. The rest leaves the simulation.

The front advances with the square root of time. A wiper can catch it
even if the water starts and ends a frame on the same side of the
blade. During expansion the solver follows the blade as a function
of distance along the strand. After detachment the usual sliding,
merging and runoff take over.

A moving bead leaves a [rivulet](shaders/stream.frag). Its older sections
stay where the bead travelled, with separate timestamps at both ends.
A receding film pinches into stationary pearls before it disappears.
Near the scuttle the local air pressure is lower. At the same road speed
a large drop can run down the bottom half and be blown up near the roof.

The blades can pick up water from the instant it lands. A bead
landing behind the blade survives until the next pass. For moving
water, the solver maps the path between successive positions into
the rotating blade frame, subdividing the arc to follow its curvature.
The point of first contact with the 8.6 mm wide strip determines
where the smear begins and where the water collects. Water arriving
late in a frame has less time to flow along the rubber. The solver
splits a frame at the top of the stroke and when the rubber parks.
At reversal, an accumulation at the end of the blade that is too
small to break free clings to the last section with its dirt intact.

The [washer](washer.sq) on the 601 sends two jets from the centre of
the bonnet, one towards each blade. The other five cars carry a pair of
twin nozzles as rally equipment. The simulation assumes a nominal
flow of 3.6 ml/s per outlet. Liquid takes 40 ms to reach the nozzles,
then follows a ballistic path under gravity with an estimate of
the airflow up the glass. The visible [spray](shaders/jet.vert) and
the landing times use the same trajectories. Each outlet feeds the
pane in 60 parcels per second, even across a slow frame or an
intermediate replay exposure. Their estimated retained volume
forms a thin sheet, a mobile core and smaller droplets. You hear
the [pump motor](washer.ts) spin up before the spray hits the glass.

[Each wiper](wiper.sq) collects water and dirt in 32 sections along
the rubber. Gravity, wind and centrifugal acceleration move the water.
A conservative one-dimensional flow calculation transfers suspended
dirt with it and feeds droplets at the heel and tip. At each reversal
the [ridge of water](shaders/ridge.frag) clings to the old contact line,
then breaks into beads at intervals based on the local capillary time.
The other blade can collect them on the return stroke. This is a thin
film approximation. A fixed wetting fraction accounts for the residue
left on the pane. As a drop reaches the rubber, the liquid already
there can dilute a muddy streak or stain a clear one. The clay that
leaves the streak joins the ridge, and vice versa.

In heavy spray, new splashes and moving beads take
priority over old clear specks after the contact and merge pass.

The renderer adds the heights of the beads, ridges, rivulets and deposits.
[view.ts](view.ts) maps each viewing ray
onto the pane so the water stays attached as the driver moves.
Spray emitters follow the player car. Switching to chase or trackside
view keeps the same drops running, colliding and being swept away.
In close exterior views on the higher setting, the outside surface of
the player’s windscreen reads that same [height field](shaders/sheet.glsl).
Its horizontal slope follows the handedness of the car.

[The lens](shaders/show.frag) traces light through the flat pane and the
curved surface of the water using Snell’s law and a refractive index of
1.333. The parallel faces of the glass cancel out of the angular calculation.
It blends refraction and internal reflection using the two Fresnel
coefficients. The forward view supplies the colours of passing lamps.
The car’s environment map approximates rays leaving the screen and
reflections back into the cabin. The brighter lower rim includes a spread
of skylight. The view stays focused on the road, from 9 metres at rest
to about 21 metres at 100 km/h. The lens projects a 3.3 mm pupil onto
the tilted glass. Six opposing pairs of rays turn with the long axis
of the resulting ellipse. Their offsets along that axis are staggered
to avoid visible rows in the rim of a splash. Together with the centre
ray, the pattern integrates any polynomial of degree five or less over
the pupil. This softens the whole outline of a drop, including rays
that just miss the water. The same coverage controls how much of the second dashboard
reflection remains. The lower-cost renderer uses the centre ray alone.

The [dashboard reflection](shaders/scuttle.vert) uses the fascia and
recessed demister vents of the selected car. After the wet road has sampled
the six car reflections, their buffer holds a view of that part of the
body reflected in the windscreen. The [lighting pass](shaders/scuttle.frag)
checks where sunlight crosses the edges of the pane and tests the trees
outside for shade. A second, fainter image comes from the outer face of
the glass. Its offset depends on the angle of incidence and the depth
of the virtual image. A wet patch weakens this second return. All six
cars use an estimated 4.8 mm laminated screen with an effective refractive
index of 1.52. The exposure compensates for light lost straight ahead.

Both views show the same three-dimensional arms and blades.
The game sends the offset and mounting angle of each arm to both
[the moving mesh](shaders/solid.vert) and [the clear patch](shaders/window.frag).
For a point at distance _d_ from the spindle and an elbow of width _e_,
the distance along the blade is _r_ = √(*d*² − *e*²). Subtracting
atan2(_e_, _r_) and the mounting angle gives the motor angle at contact.
The two ends of the blade therefore clear the same film as the
[water simulation](rain.sq).
The right-hand-drive Toyota mirrors the linkage. Its front blades
measure 450 mm on the driver's side and 425 mm on the passenger side
in the game. The pivots are 526 mm apart, with the driver's spindle
18 mm higher up the glass. The elbows hold the rubber 49 mm off the
radial line. These are estimates based on the head-on view on
[Toyota catalogue pages 6–7](https://www.toyota.co.jp/jpn/company/history/75years/vehicle_lineage/catalog/60009032/html5.html#page=6)
and the [early GT Apex](https://commons.wikimedia.org/wiki/File:1983-1985_Toyota_Sprinter_Trueno_GT_Apex.jpg).
The E30 uses a pair of [nominal 510 mm blades](https://www.e30zone.net/e30wiki/index.php/Wipers),
also listed as [20 inches](https://www.fcpeuro.com/BMW-parts/325i/Wiper-Blade/?year=1987).
The 521 mm distance between pins, 60 mm offset from the line through
each spindle and park angle of about 4° are estimates for the left-hand-drive
car. A raised arm carries the rubber over the lower seal. Water from
the middle of the passenger blade lands within the driver's return arc.
On the 601, the [arms and blades](https://www.trabantwelt.de/Scheibenwischer-Paar-komplett-schwarz-Trabant-601-1.1/20301)
form an elbow. The 300 mm strips sit 39 mm off the radial line.
The passenger blade parks 3.5° above horizontal and sweeps a tip
radius of about 379 mm. The driver's blade parks at 8.1° and sweeps
about 402 mm. The 410 mm spindle spacing, offsets and park angles
are estimates based on [the 1986 saloon in motion](https://commons.wikimedia.org/wiki/File:Trabant_P_601_S,_Bj._1986_%28Foto_Sp_2016-06-05%29.JPG)
and [a 1989 car seen head-on](https://commons.wikimedia.org/wiki/File:Trabant_601_S_from_1989_original_condition_I.jpg).
The [cream saloon](https://commons.wikimedia.org/wiki/File:Cream_Trabant_601_S_front_view.jpg)
has a steeper passenger blade.
A drop or leaf meets the offset rubber. Angular acceleration also drives
water along the blade, including during the faster wash cycle.
The Mk I carries the driver's anti-lift foil described by the
[RS Owners Club](https://www.rsownersclub.co.uk/rs-marques/escorts/escort-mk1/mk1-rs2000/).
The [white car](https://commons.wikimedia.org/wiki/File:Ford_Escort_RS2000_MkI.jpg)
and [green 1974 car](https://commons.wikimedia.org/wiki/File:1974_Ford_Escort_RS2000_2.jpg)
show the parked blades from opposite sides. The game mirrors that layout
for left-hand drive. The 400 mm driver's blade parks about 1° above
horizontal and the 375 mm passenger blade at about 10°. The 580 mm
pitch, 74 mm elbows, lengths and angles are photo estimates. Both
spindles turn through the same 81°. At reversal the spill from low on
the passenger blade crosses the driver's return arc. Water farther up
the blade stays beyond its tip.

The Golf uses two [nominal 18-inch Valeo blades](https://www.heritagepartscentre.com/uk/191998003-valeo-18-inch-wiper-blade.html)
with 450 mm strips. The driver's arm carries a spoiler. The driver
and passenger blades park about 1° and 4.5° above horizontal. The
600 mm spindle spacing, offsets and 77° throw are estimates using
the parked pair in B2025NR00401 and the
[1984 GTI](https://commons.wikimedia.org/wiki/File:1984_Volkswagen_Golf_GTi_1.8.jpg),
accounting for steering side. Only part of a spill near the passenger
heel lies within reach of the other blade at the top stop.

The 205 uses two [nominal 18-inch blades](https://www.wiperblades.co.uk/collections/peugeot-205-1983-to-1998-windscreen-wiper-blades).
Check the 450 mm strips against the [105 PS GTI fitment list](https://www.mister-auto.com/balai-d-essuie-glace-peugeot-205-298-264289-gv/).
The driver's blade carries a short deflector. Compare the lower seal,
pivots, vent slots and washer nozzles in the brochure and the Lane
Motor Museum photograph. The 548 mm spindle pitch, 296 mm spacing
between twin washer jets, park angles of 2.9° and 6.3° and 76° stroke
are estimates. On the return stroke the driver's blade picks up water
shed near the heel of the passenger blade. Drops from the middle
of that blade stay outside the overlap.

[rain.sq](rain.sq) supplies
the pivots and sweep both to the simulation and to the shaders.
The browser test projects the contact edges of both strips onto
each pane at 201 angles. It checks that every section stays at least
8 mm inside the seal, including the curved lower corners.

Each driver speeds up the motor in heavy rain and lets it
park between strokes in drizzle. The swish follows the signed speed of
the blade. The Toyota, Golf and 205 have a separate rear arm that
clears a fan across the hatch every four seconds.

The player's rear pane runs the same [water simulation](rain.sq) as
the windscreen. A rear blade takes 1.56 seconds to sweep and return.
Each pass collects water in 32 sections along the rubber. In a rear
view the 205 spindle sits about 96 mm left of centre. Its elbow holds
a 450 mm strip 126 mm off the pivot line. The parked blade points
right, just above the lower seal. Water collects along the strip but
smears along circles centred on the spindle. Each point on the strip
therefore has its own radius and angular offset. The Golf spindle
is 82 mm to the left of centre. Its 400 mm blade runs between radii of 125 and 525 mm
and parks about 46 degrees left of vertical. On the Trueno the spindle
sits on the painted hatch about 235 mm left of centre. Its arm parks
towards the right. The elbow offsets the 450 mm blade by 88 mm, so
its inner and outer tips follow arcs of roughly 295 and 737 mm. Each motor, water release,
cleared area and shader follows the corresponding arc. The geometry
test checks the rubber against each curved opening at 601 positions.
The three saloons rely on gravity, airflow and acceleration alone. Turning the
camera away leaves the drops in motion. In addition to direct impacts,
the wake returns a small, estimated share of the tyre spray and clay
to the lower glass, independently on each side.

The [rear wiper sound](rear-wiper.ts) follows that same crank angle.
One track models a small electric motor with an assumed 51 to 1
reduction, the load at reversal and a switch that clicks as the arm
parks. The second follows the speed of the rubber and gets quieter in
heavy rain. Both travel through the car's spatial audio path. Seeking a
replay picks up at the corresponding point in the stroke. Half speed
slows both tracks together and the motor stays silent between sweeps.

The exterior view can see both screens from above. They have separate
height fields with one texel per millimetre. The longer rear field
covers 1.28 m up the glass. The smaller graphics preset and other cars
use an [analytical pass](shaders/window.frag) that estimates wetness
from the time since a blade last passed. [Smaller beads](shaders/pane.glsl)
cling to the window. Heavier drops follow winding paths down the pane,
leaving narrow trails. Speed and distance pull streaks back along the
side windows. The exposed wing mirror bends its live rear view under
the same pattern of water. The interior mirror stays dry.

On the higher setting, the renderer traces the view through both
interfaces of a drop into the lit cabin or scenery behind the window.
For the exterior view, the blur buffer holds a temporary copy of just
the regions behind the nearby panes. Refraction reaches up to 3% of the
image height and a depth test keeps the rays from picking up foreground
objects.

The [window shader](shaders/window.frag) draws the far panes of a
nearby car first and updates the same rectangles. A drop on the near
window can then bend the image of the far window, its heater wires
and the forest beyond. Opaque depth keeps the driver and the pillars
in front of the far glass. The second layer fades out between 2 and
10 m. The car containing the camera and the smaller graphics preset
skip this extra draw.

For a dry pane the shader uses a refractive index of 1.52. It sums
internal reflections separately for both polarisations, with absorption
along the actual path through the glass. Looking straight through, the
green channel transmits about 80% through the windscreen, 77% through
a side window and 71% through the rear. These are colour choices shared
by all six cars. The game has no period tint measurements for them.

The [driver's view](shaders/side.frag) draws the same door glass after
the scenery has taken on its motion blur. Drops refract the sharp image
already saved for rain. The front and rear quads stay out of this pass
so the wiped windscreen gets a single layer of water. Both the front
and side windows use the [same optics](shaders/drop.glsl) for light
bending through a droplet and reflecting back into the water at shallow
angles. The side view projects the driver's pupil onto the window.
The row lengths of this projection bound the ellipse of all 13 rays.
If no bead or winding trail can reach it, the centre sample is enough.
A photograph supplies a single ray for each aperture position instead.

The [paint finish](shaders/light.frag) treats the body colour as diffuse
light returned by dry enamel under an even sky. The clear resin and
water have refractive indices of 1.51 and 1.333. The shader follows
both polarisations through the two interfaces, including light that
bounces back and forth. It also accounts for light scattered back to
the pigment inside the resin. At normal incidence the surface returns
about 4.13% of the light when dry and 2.41% if covered by water.
Beads and splashes change that mixture pixel by pixel. The local
reflection cube supplies the colours of the canopy and the ground on
the nearest panels. Each headlamp has its own direction and angular
size, which broadens the highlight as another car closes in.

In full quality the red and reversing lamps on a nearby car reflect
in the clear coat even when the lenses are outside the picture. The
shader approximates each lens by a rectangle at its measured width
and height, facing back along the car's axis. It clips the rectangle
against the panel's tangent plane and integrates a transformed cosine
over the visible part. The lobe starts at the mirror direction and
broadens towards the surface normal at grazing angles. The fit is for
glossy GGX reflections. It fades out as roughness rises from 0.20 to
0.36. Mud and rough gravel keep their broader lighting.

This uses the edge integration approach from
[Heitz, Dupuy, Hill and Neubelt](https://eheitzresearch.wordpress.com/415-2/)
and the idea of streaming the clipped edges from
[Pen's area lights](https://github.com/mewhhaha/pen/blob/8e0b44a96c98cab0196d3be3ca0b3c18fa322eef/crates/pen-render/src/shaders/lights.wgsl).
The game fits the lobe directly in the shader. It needs no new texture
or extra render pass. The rectangle approximates the emitting glass
as a whole, so individual lens flutes and occlusion by a third car
are outside this local reflection model.

[Water on the paint](shaders/coat.glsl) uses a three-dimensional grid
fixed to the body. Projecting each bead onto the local tangent plane
keeps the highlights continuous over a rolled wing or a panel joint.
The finer beads fade out as the pixel footprint grows. Larger drops
draw winding trails down the doors. On the bonnet and roof, the
distance travelled advances the water towards the rear of the car.
The ivory roof of the Trabant uses a second enamel colour under the
same wet coating. On parts such as the roof and the tyres, the shader
keeps the calculated shading separate from the byte that identifies
the material variant.

The [rain clock](shaders/arrival.glsl) gives the paint ripple and the
[airborne beads](shaders/rebound.vert) the same impact time and position
within each 125 mm square. The higher setting samples the top of the
painted mesh on a [20 mm grid](projection.ts). It rejects steep slopes
and steps next to the glass. A strike launches three secondary drops.
Their flight follows gravity and drag towards the airflow along the
panel, using the motion of the body between frames. The motion is
evaluated from the time of impact so a dropped frame cannot add a kick.

For a bead large enough to resolve, the [rain shader](shaders/fall.frag)
refracts a viewing ray twice through a sphere, checking the bonnet below
it before sampling the forest. The angle to the light and shadows from
the trees determine the glint. Both falling and rebounding drops spread
their light across the [camera exposure](shaders/rainfall.glsl).

[spray.sq](spray.sq) places the impact at its current position on the
tilted windscreen. Only a hit from outside can throw rain or soil onto
the glass. Wider mist clouds can overlap just part of the window. The
sound pans across the cabin. Dirt slows the beads until fresh rain
dilutes them or the blades carry them away. The [film](shaders/sheet.glsl)
stores the depth of suspended soil separately from the height of the
water. The [driver's view](shaders/show.frag) estimates light loss
along the refracted path through the soil. Thin streaks stay translucent
and warm, and the densest clumps obscure the view until wiped.

[sound.sq](sound.sq) synthesises the engine firing pulses, transmission, road
noise and all five rival engines in stereo. [mixer.ts](mixer.ts) blends this with
original sound effects generated with OpenAI Sound. The local `forest.mp3`
contains looped idle, intake, exhaust, rain, gravel, crowd and steel
scrape sounds, plus individual wiper, gear, water, impact and stone sounds. The recordings were filtered,
pitch-stabilised and crossfaded for playback. They approximate the sound
of the specified vehicles.

[Lever sounds](levers.ts) use the same poses as the gloves in the cabin.
The first knock comes as the hand takes the selector, the second as it
seats in the next slot. Their spacing follows the throw, even at half
speed. The one-second `levers.mp3` holds two pairs of handbrake pulls
and spring returns, also generated with OpenAI Sound. Both levers pan
towards the transmission tunnel. A replay jump resets the contacts
without sounding any movements skipped by the jump.

Roadside cameras use the radial velocities of the microphone and the
six engines to shift their pitches. On the bank, the stereo microphones
face the middle of the road while the lens follows the car. A car can go
from left to right in the headphones while staying in the middle of the
shot. Impacts, reflections and spectators share that axis. In moving
shots the microphones turn and travel with the camera. The player's
tachometer always reads crankshaft speed.

Each rival keeps a crank phase, intake resonance, exhaust resonance
and stereo position even when another car passes between it and the
listener. Cycle-to-cycle variation is greatest on the two-stroke at
small throttle openings. Distance softens high frequencies, with the
exhaust louder behind the car. Speed, slip and water at the four wheels
set the strength of the tyre hiss travelling with each engine.

Try the roadside cameras on headphones. The six engines and the four
nearby wheel wells each have a pair of ear filters and 32 samples of
history in [sound.sq](sound.sq). Low engine notes wrap around the head.
The nearer ear hears the sharper hiss of the tyres more clearly and
gets the sound first. At a side-on pass the 200 Hz firing note of a
four-cylinder engine at 6,000 rpm arrives about 0.75 ms earlier there.

The target is the acoustic pressure on a rigid sphere of radius 87.5 mm
in a plane wave. For a signed projection `p` on the ear axis, take
`x = p cos(15°)`. Evaluate the spherical wave expansion with zero normal
velocity on the surface at `x` and `−x`, relative to the response at zero.
Fit the relative phase and levels at 25 lateral positions across 76 frequencies
from 65 Hz to 14.5 kHz. A four-point Lagrange delay supplies the main
path difference `R (asin(x) + x) / c` with a small correction for filter
phase. Smooth the distance between the two read positions and the
direction at 32 kHz. The poles stay fixed as the source moves. This
symmetric model cannot distinguish a car ahead from one directly behind
by ear shape alone.

The [engine and gravel loops](mixer.ts) share these timing and gain
targets. [ears.ts](ears.ts) rebuilds the two filters and high shelf
at the audio device's sample rate. Each recording feeds both ears
through a pair of variable delays. The rain bed retains its recorded
stereo field.

Each wheel excites its own set of filters. Wheel speed sets the 68-block
tread frequency. Load and slip control a rubber resonance and the strike
rate of gravel in the wheel well. Water softens the scuff and adds hiss.
A locked wheel loses the tread tone and continues to scrape. A wheel
in the air stops exciting all four filters. The ring-down continues across
audio packets. The front and rear arches have different resonances.
Their stereo positions follow the camera, so the two front tyres move to
the same side of the image when looking across the cabin. The position
of the fine spray follows the tyres throwing it.

For larger pieces, [impacts.sq](impacts.sq) uses the struck triangle,
the speed normal to its surface and an estimate of the particle mass.
Each blow has its own time within the frame, even when a stone bounces
twice. The microphone can move while sound travels at 343 m/s. A car
coming past a fixed camera also changes pitch. Riding inside attenuates
blows on other cars.

[impacts.ts](impacts.ts) models a panel as a thin plate with damped
resonances. It uses six approximate responses for body steel, glazing,
the Trabant’s Duroplast skin, the floor, lamp lenses and trim. Each
response has four strike regions. A hard blow adds one of 16 short
attacks from the gravel recording. Dirt has a softer onset and a parcel
of water has a longer noise tail. For individual water drops up to
5.4 mm across, a short force pulse also excites the struck plate.
Normal momentum sets the level. The ratio of diameter to closing speed
sets the attack while the panel keeps its natural frequencies. These
are sound design estimates.
The mixer sums all audible hits into one stereo buffer per frame before
cabin filtering and forest reflections. Seeking fades the old tails.

The gearbox sound follows the teeth in [fleet.sq](fleet.sq). Mean driven
wheel speed sets the final-drive and output shaft speeds. Lock both rear
wheels in the Trueno and those tones stop. At ten wheel revolutions per
second in the factory car, the 43-tooth crown produces 430 contacts per
second. In second gear the 31-tooth driven gear meshes at 1,333 Hz.
Fourth connects the shafts directly. The constant mesh on the layshaft
still turns under very little load. The fictional Cup builds keep the
pinion and vary the effective final ratio continuously.

[motion.sq](motion.sq) passes the signed clutch torque to the synthesiser.
It distinguishes pulling, engine braking and freewheeling in the 601.
Torque reversals take up backlash and excite a short knock. The shaft
response to combustion, tooth runout, louder reverse gear, case resonances
and sound levels are estimates.

When AudioWorklet is available, [motor.ts](motor.ts) receives 79 control
values per update and runs the Squid `motor` process on the audio thread.
The browser shares the compiled code and gives the synthesizer its own
memory. Each call generates 128 stereo samples at 32 kHz. Cubic
interpolation adapts that stream to the output device. On a slow
graphics frame the engine keeps firing at its last rpm. The game also
generates PCM directly while the worklet starts, if it fails or if the
browser lacks the API.

[acoustics.sq](acoustics.sq) estimates six early reflections of the car
and road sounds. On each side the steel rail, earth bank and trees have
different delays, directions and high-frequency roll-offs. Delay is the
extra distance to a mirrored source divided by 343 m/s. Rail coverage
comes from the collision map. The height of the shoulder and the density
of the planted trees affect the other four paths. Each face is a local
vertical plane. The car and nearby traffic share one source for this
approximation. The direct engines retain their individual positions.
[mixer.ts](mixer.ts) fades the returns during a camera cut and lets
the delays refill after seeking through a replay.

Each viewing area contributes to the level, stereo position and Doppler
shift of the crowd. The cockpit filters the cheers and the co-driver
turns the level down during calls. The garage silences this channel.

The co-driver calls the same apex as the display. The call moves earlier
at speed and on tight bends. A bookmark in metres prevents a second call
after a recovery. The 18 original OpenAI Sound speech clips in `calls.mp3`
are trimmed, levelled and filtered for a helmet intercom. The engine
drops a few decibels during each call. Cues in the mixer's tenth word
are 1–6 left, 7–12 right, 13–16 countdown, 17 final lap, 18 finish.
Zero means no new call, −1 silences the intercom.

## Car detail at a distance

The full-size body is available as soon as the guest builds it. With the
driver's camera, [the index buffer](elements.ts) skips bodywork behind the
bonnet cut while keeping both articulated wipers. It shares the vertex
buffer with the exterior views.

A background worker uses [meshoptimizer](meshoptimizer-MIT.txt) to build
a second set of triangles for each rival’s body, seated driver and
helmet. Each part uses the original vertex buffer. The shell keeps
the steering, levers, wipers, lamps and plates. The driver keeps the
harness, buckles and cuff and elbow seams. The worker unfolds the two
sleeves along separate axes and measures them in metres, allowing for
the extra stretch as the fabric twists.

The renderer projects the [error estimate](distance.ts) onto the near
end of the car through the current lens. For the driver it reserves
12 mm for movement, three times the reduction target. Each part
switches down at 0.68 render pixels and back up at 0.83 pixels.
Close passes and the player’s car use the full mesh. If workers
are unavailable the full mesh stays in use.
The simplified closed shells used for shadows, reflections and very
distant traffic come from [body.sq](body.sq).

## Working on the race

From `website/`, run `pnpm build:games squid drive` after Squid changes.
Run `squid test src/games/drive/checks.sq` for the six engine curves,
ratios, acceleration, braking, weight transfer, assists, freewheel,
contacts, passing, spray, sound and replay timing. Run
`node scripts/test-drive.mjs` to exercise the compiled process and
`pnpm check` to check the site. Run `pnpm dev`, open the examples page
at `#drive` and press Play to test the renderer. The game uses WebGL 2 with
floating-point colour buffers. Use a browser with hardware acceleration.
The road resolution follows frame times. Instruments and overlays keep
the canvas resolution. Software renderers and touch devices reporting at
most 4 GB of memory use smaller maps, fewer nearby trees and a reflection
probe in place of screen-space ray marching. CPU rasterisation can still
be too slow for real-time driving. The poster is a 960 × 600 capture of the actual game.

The 4,418,243-byte module was built with
[Squid aa51c98](https://github.com/mewhhaha/squid-lang/commit/aa51c9862f4437c9581437c7f1dae346359d84f3).
The CLI still reports 0.25.0 at this revision. The compiler was built
with `--dev --inline=-O2 --units 6`, which leaves native C optimisation
off. The time on the examples page measures 15 uncached builds with
that development compiler. It measures compilation separately from
loading the game or running a frame.
