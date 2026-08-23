package main

import "core:fmt"
import "core:math"
import rl "vendor:raylib"
import ecs "../ode_ecs"
import jph "../jolt"


PLAYER_SCALE :: f32(1.0)
FLOOR_Y      :: f32(0.0)
GRAVITY      :: f32(-20.0)

PLAYER_CAPSULE_RADIUS      :: f32(0.35)
PLAYER_CAPSULE_HALF_HEIGHT :: f32(0.55)

PLAYER_SPEED      :: f32(6.0)
MODEL_YAW_OFFSET  :: f32(0.0)

CAMERA_START_HEIGHT :: f32(25.0)
CAMERA_DISTANCE     :: f32(14.0)
CAMERA_STEP         :: f32(1.0)

OBJECT_LAYER_NON_MOVING: jph.ObjectLayer = 0
OBJECT_LAYER_MOVING:     jph.ObjectLayer = 1
OBJECT_LAYER_COUNT :: 2

BROAD_PHASE_NON_MOVING: jph.BroadPhaseLayer = 0
BROAD_PHASE_MOVING:     jph.BroadPhaseLayer = 1
BROAD_PHASE_COUNT :: 2


Transform :: struct {
	position: [3]f32,
	scale:    f32,
    rotation_y: f32,
}

Player_Controller :: struct {
	speed: f32,
}

Physics_Body :: struct {
	id:              jph.BodyID,
	visual_y_offset: f32,
}

Velocity :: struct {
	value: [3]f32,
}

Model_Renderer :: struct {
	model: ^rl.Model,
}

Box_Renderer :: struct {
	size:  [3]f32,
	color: rl.Color,
}


main :: proc() {
	// ------------------------------------------------------------
	// Raylib
	// ------------------------------------------------------------

	rl.InitWindow(1280, 720, "ODE ECS - 3D")
	defer rl.CloseWindow()

	rl.SetTargetFPS(60)

    camera_height := CAMERA_START_HEIGHT


	camera := rl.Camera3D{
        position   = [3]f32{0, camera_height, CAMERA_DISTANCE},
        target     = [3]f32{0, 0, 0},
        up         = [3]f32{0, 1, 0},
        fovy       = 45,
        projection = .PERSPECTIVE,
    }


	// ------------------------------------------------------------
	// Load our soldier
	// ------------------------------------------------------------


    model_path: cstring = "assets/models/Character_Soldier.gltf"

    fmt.println("Working directory: ", rl.GetWorkingDirectory())
    fmt.println("Model exists: ", rl.FileExists(model_path))

    soldier_model := rl.LoadModel(model_path)

    fmt.println("Mesh count: ", soldier_model.meshCount)
    fmt.println("Material count: ", soldier_model.materialCount)

    // if !rl.IsModelValid(soldier_model) {
    //     fmt.println("ERROR: Failed to load soldier model")
    //     return
    // }
    if soldier_model.meshCount == 0 {
        fmt.println("ERROR: Soldier model has no meshes")
        return
    }

    defer rl.UnloadModel(soldier_model)

	// soldier_model := rl.LoadModel(
	// 	"assets/models/Character_Soldier.gltf",
	// )
	// defer rl.UnloadModel(soldier_model)

	// assert(rl.IsModelValid(soldier_model))

	soldier_bounds := rl.GetModelBoundingBox(soldier_model)

    // ------------------------------------------------------------
    // Jolt Physics
    // ------------------------------------------------------------

    assert(jph.Init(), "Failed to initialize Jolt")
    defer jph.Shutdown()

    fmt.println("Jolt initialized")

    job_system := jph.JobSystemThreadPool_Create(nil)
    assert(job_system != nil)
    defer jph.JobSystem_Destroy(job_system)


    // Object collision rules
    object_layer_filter :=
        jph.ObjectLayerPairFilterTable_Create(OBJECT_LAYER_COUNT)

    assert(object_layer_filter != nil)

    jph.ObjectLayerPairFilterTable_EnableCollision(
        object_layer_filter,
        OBJECT_LAYER_MOVING,
        OBJECT_LAYER_MOVING,
    )

    jph.ObjectLayerPairFilterTable_EnableCollision(
        object_layer_filter,
        OBJECT_LAYER_MOVING,
        OBJECT_LAYER_NON_MOVING,
    )


    // Broad phase layers
    broad_phase_interface :=
        jph.BroadPhaseLayerInterfaceTable_Create(
            OBJECT_LAYER_COUNT,
            BROAD_PHASE_COUNT,
        )

    assert(broad_phase_interface != nil)

    jph.BroadPhaseLayerInterfaceTable_MapObjectToBroadPhaseLayer(
        broad_phase_interface,
        OBJECT_LAYER_NON_MOVING,
        BROAD_PHASE_NON_MOVING,
    )

    jph.BroadPhaseLayerInterfaceTable_MapObjectToBroadPhaseLayer(
        broad_phase_interface,
        OBJECT_LAYER_MOVING,
        BROAD_PHASE_MOVING,
    )


    // Object -> broad phase filtering
    object_vs_broad_phase_filter :=
        jph.ObjectVsBroadPhaseLayerFilterTable_Create(
            broad_phase_interface,
            BROAD_PHASE_COUNT,
            object_layer_filter,
            OBJECT_LAYER_COUNT,
        )

    assert(object_vs_broad_phase_filter != nil)


    // Physics world
    physics_settings := jph.PhysicsSystemSettings{
        maxBodies                     = 1024,
        numBodyMutexes                = 0,
        maxBodyPairs                  = 1024,
        maxContactConstraints         = 1024,
        broadPhaseLayerInterface      = broad_phase_interface,
        objectLayerPairFilter         = object_layer_filter,
        objectVsBroadPhaseLayerFilter = object_vs_broad_phase_filter,
    }

    physics_system :=
        jph.PhysicsSystem_Create(&physics_settings)

    assert(physics_system != nil)
    defer jph.PhysicsSystem_Destroy(physics_system)

    body_interface :=
        jph.PhysicsSystem_GetBodyInterface(physics_system)

    assert(body_interface != nil)


    // Match the gravity you've already been using.
    gravity := jph.Vec3{0, -20, 0}

    jph.PhysicsSystem_SetGravity(
        physics_system,
        &gravity,
    )

    fmt.println("Jolt physics world initialized")


	// ------------------------------------------------------------
	// ECS
	// ------------------------------------------------------------

	db: ecs.Database
	assert(ecs.init(&db, entities_cap = 128) == nil)
	defer ecs.terminate(&db)


	transforms: ecs.Table(Transform)
	models:     ecs.Table(Model_Renderer)
	boxes:      ecs.Table(Box_Renderer)
	velocities: ecs.Table(Velocity)
    players: ecs.Table(Player_Controller)
    physics_bodies: ecs.Table(Physics_Body)

	assert(ecs.table_init(&transforms, db = &db, cap = 128) == nil)
	assert(ecs.table_init(&models,     db = &db, cap = 128) == nil)
	assert(ecs.table_init(&boxes,      db = &db, cap = 128) == nil)
	assert(ecs.table_init(&velocities, db = &db, cap = 128) == nil)
    assert(ecs.table_init(
        &players,
        db = &db,
        cap = 128,
    ) == nil)
    assert(ecs.table_init(
        &physics_bodies,
        db = &db,
        cap = 128,
    ) == nil)

	// ------------------------------------------------------------
	// Views
	// ------------------------------------------------------------

	model_view: ecs.View
	box_view: ecs.View
    physics_sync_view: ecs.View
    player_view: ecs.View

	assert(ecs.view_init(
		&model_view,
		&db,
		{&transforms, &models},
	) == nil)

	assert(ecs.view_init(
		&box_view,
		&db,
		{&transforms, &boxes},
	) == nil)

    assert(ecs.view_init(
        &physics_sync_view,
        &db,
        {&transforms, &physics_bodies},
    ) == nil)

    assert(ecs.view_init(
        &player_view,
        &db,
        {&transforms, &velocities, &players, &physics_bodies},
    ) == nil)

	// ------------------------------------------------------------
	// Soldier entity
	// ------------------------------------------------------------

	soldier, err := ecs.create_entity(&db)
	assert(err == nil)

	transform, transform_err := ecs.add_component(&transforms, soldier)
	assert(transform_err == nil)

	transform^ = Transform{
		position = [3]f32{0, 5, 0},
		scale    = PLAYER_SCALE,
	}

	model_renderer, model_renderer_err := ecs.add_component(&models, soldier)
	assert(model_renderer_err == nil)

	model_renderer^ = Model_Renderer{
		model = &soldier_model,
	}

	velocity, velocity_err := ecs.add_component(&velocities, soldier)
	assert(velocity_err == nil)

	velocity^ = Velocity{}

    player_controller: ^Player_Controller
    player_controller, err =
        ecs.add_component(&players, soldier)

    assert(err == nil)

    player_controller^ = Player_Controller{
        speed = PLAYER_SPEED,
    }

	// ------------------------------------------------------------
	// Platform entity
	//
	// Cube center is -0.5 and height is 1,
	// therefore the top surface is exactly Y = 0.
	// ------------------------------------------------------------

	platform, platform_err := ecs.create_entity(&db)
	assert(platform_err == nil)

	platform_transform, platform_transform_err := ecs.add_component(&transforms, platform)
	assert(platform_transform_err == nil)

	platform_transform^ = Transform{
		position = [3]f32{0, -0.5, 0},
		scale    = 1,
	}

	platform_box, platform_box_err := ecs.add_component(&boxes, platform)
	assert(platform_box_err == nil)

	platform_box^ = Box_Renderer{
		size  = [3]f32{20, 1, 20},
		color = rl.GRAY,
	}

    // ------------------------------------------------------------
    // Jolt player body
    // ------------------------------------------------------------

    player_shape := jph.CapsuleShape_Create(
        PLAYER_CAPSULE_HALF_HEIGHT,
        PLAYER_CAPSULE_RADIUS,
    )
    assert(player_shape != nil)

    capsule_half_total :=
        PLAYER_CAPSULE_HALF_HEIGHT +
        PLAYER_CAPSULE_RADIUS

    // Align the visual model's feet with the bottom of the capsule.
    visual_y_offset :=
        -capsule_half_total -
        soldier_bounds.min[1] * PLAYER_SCALE

    player_body_position := jph.RVec3{
        transform.position[0],
        transform.position[1] - visual_y_offset,
        transform.position[2],
    }

    player_body_settings :=
        jph.BodyCreationSettings_Create3(
            cast(^jph.Shape)player_shape,
            &player_body_position,
            nil,
            .Dynamic,
            OBJECT_LAYER_MOVING,
        )

    assert(player_body_settings != nil)

    // Translation only: X/Y/Z.
    // The capsule cannot fall over or rotate.
    jph.BodyCreationSettings_SetAllowedDOFs(
        player_body_settings,
        cast(jph.AllowedDOFs)(7),
    )

    // We directly control horizontal velocity.
    jph.BodyCreationSettings_SetFriction(
        player_body_settings,
        0,
    )

    player_body_id :=
        jph.BodyInterface_CreateAndAddBody(
            body_interface,
            player_body_settings,
            .Activate,
        )

    jph.BodyCreationSettings_Destroy(player_body_settings)
    jph.Shape_Destroy(cast(^jph.Shape)player_shape)

    defer jph.BodyInterface_RemoveAndDestroyBody(
        body_interface,
        player_body_id,
    )

    fmt.println(
        "Physics bodies before add: ",
        len(ecs.slice(&physics_bodies)),
    )

    existing_physics_body :=
        ecs.get_component(&physics_bodies, soldier)

    fmt.println(
        "Soldier already has Physics_Body: ",
        existing_physics_body != nil,
    )

    physics_body, physics_body_err :=
        ecs.add_component(&physics_bodies, soldier)

    if physics_body_err != nil {
        fmt.println("Physics_Body ECS error:", physics_body_err)
    }

    assert(physics_body_err == nil)

    physics_body^ = Physics_Body{
        id              = player_body_id,
        visual_y_offset = visual_y_offset,
    }

    // ------------------------------------------------------------
    // Jolt floor body
    // ------------------------------------------------------------

    floor_half_extents := jph.Vec3{
        10,
        0.5,
        10,
    }

    floor_shape := jph.BoxShape_Create(
        &floor_half_extents,
        jph.DEFAULT_CONVEX_RADIUS,
    )
    assert(floor_shape != nil)

    floor_position := jph.RVec3{
        0,
        -0.5,
        0,
    }

    floor_settings :=
        jph.BodyCreationSettings_Create3(
            cast(^jph.Shape)floor_shape,
            &floor_position,
            nil,
            .Static,
            OBJECT_LAYER_NON_MOVING,
        )

    assert(floor_settings != nil)

    floor_body_id :=
        jph.BodyInterface_CreateAndAddBody(
            body_interface,
            floor_settings,
            .DontActivate,
        )

    jph.BodyCreationSettings_Destroy(floor_settings)
    jph.Shape_Destroy(cast(^jph.Shape)floor_shape)

    defer jph.BodyInterface_RemoveAndDestroyBody(
        body_interface,
        floor_body_id,
    )

    // platform_physics, platform_physics_err :=
    //     ecs.add_component(&physics_bodies, platform)

    // assert(platform_physics_err == nil)

    // platform_physics^ = Physics_Body{
    //     id              = floor_body_id,
    //     visual_y_offset = 0,
    // }

    jph.PhysicsSystem_OptimizeBroadPhase(physics_system)

	// ------------------------------------------------------------
	// Game loop
	// ------------------------------------------------------------

	for !rl.WindowShouldClose() {
		dt := rl.GetFrameTime()

        // ============================================================
        // Temporary camera tuning
        // ============================================================

        camera_changed := false

        if rl.IsKeyPressed(.UP) {
            camera_height += CAMERA_STEP
            camera_changed = true
        }

        if rl.IsKeyPressed(.DOWN) {
            camera_height -= CAMERA_STEP

            if camera_height < 1 {
                camera_height = 1
            }

            camera_changed = true
        }

        if camera_changed {
            camera_angle :=
                math.atan2(
                    f64(camera_height),
                    f64(CAMERA_DISTANCE),
                ) * 180.0 / math.PI

            fmt.printf(
                "Camera -> Height: %.1f | Distance: %.1f | Angle: %.1f degrees\n",
                camera_height,
                CAMERA_DISTANCE,
                camera_angle,
            )
        }

        // ============================================================
        // Player input
        // ============================================================

        player_transforms := ecs.slice(&player_view, Transform)
        player_velocities := ecs.slice(&player_view, Velocity)
        player_controllers := ecs.slice(&player_view, Player_Controller)
        player_physics_bodies := ecs.slice(&player_view, Physics_Body)

        for i in 0..<len(player_transforms) {
            v := player_velocities[i]
            controller := player_controllers[i]

            move_x: f32 = 0
            move_z: f32 = 0

            if rl.IsKeyDown(.W) {
                move_z -= 1
            }

            if rl.IsKeyDown(.S) {
                move_z += 1
            }

            if rl.IsKeyDown(.A) {
                move_x -= 1
            }

            if rl.IsKeyDown(.D) {
                move_x += 1
            }

            // Prevent diagonal movement from being faster
            length := math.sqrt(
                move_x * move_x +
                move_z * move_z,
            )

            if length > 0 {
                move_x /= length
                move_z /= length
            }

            v.value[0] = move_x * controller.speed
            v.value[2] = move_z * controller.speed

            body := player_physics_bodies[i]

            jolt_velocity: jph.Vec3

            jph.BodyInterface_GetLinearVelocity(
                body_interface,
                body.id,
                &jolt_velocity,
            )

            // We control X/Z.
            // Jolt retains control of Y for gravity.
            jolt_velocity[0] = v.value[0]
            jolt_velocity[2] = v.value[2]

            jph.BodyInterface_SetLinearVelocity(
                body_interface,
                body.id,
                &jolt_velocity,
            )

            if move_x != 0 || move_z != 0 {
                jph.BodyInterface_ActivateBody(
                    body_interface,
                    body.id,
                )
            }
        }

		// ========================================================
		// Physics system
		// ========================================================

		// physics_transforms := ecs.slice(&physics_view, Transform)
		// physics_velocities := ecs.slice(&physics_view, Velocity)
		// physics_colliders  := ecs.slice(&physics_view, Ground_Collider)

		// for i in 0..<len(physics_transforms) {
		// 	t := physics_transforms[i]
		// 	v := physics_velocities[i]
		// 	c := physics_colliders[i]


		// 	// Gravity
		// 	v.value[1] += GRAVITY * dt


		// 	// Integrate velocity
		// 	t.position[0] += v.value[0] * dt
		// 	t.position[1] += v.value[1] * dt
		// 	t.position[2] += v.value[2] * dt


		// 	// Bottom of the actual model
		// 	model_bottom :=
		// 		t.position[1] +
		// 		c.local_min_y * t.scale


		// 	// Simple platform collision
		// 	if model_bottom < FLOOR_Y {
		// 		t.position[1] =
		// 			FLOOR_Y -
		// 			c.local_min_y * t.scale

		// 		v.value[1] = 0
		// 	}
		// }

        

        // ============================================================
        // Jolt physics
        // ============================================================

        _ = jph.PhysicsSystem_Update(
            physics_system,
            dt,
            1,
            job_system,
        )


        // ============================================================
        // Sync Jolt -> ECS
        // ============================================================

        physics_transforms :=
            ecs.slice(&physics_sync_view, Transform)

        physics_body_components :=
            ecs.slice(&physics_sync_view, Physics_Body)

        for i in 0..<len(physics_transforms) {
            t := physics_transforms[i]
            body := physics_body_components[i]

            body_position: jph.RVec3

            jph.BodyInterface_GetPosition(
                body_interface,
                body.id,
                &body_position,
            )

            t.position[0] = body_position[0]
            t.position[1] =
                body_position[1] +
                body.visual_y_offset
            t.position[2] = body_position[2]
        }

        // ============================================================
        // Camera follow
        // ============================================================

        player_transforms = ecs.slice(&player_view, Transform)

        if len(player_transforms) > 0 {
            player_transform := player_transforms[0]
            p := player_transform.position

            camera.target = [3]f32{
                p[0],
                p[1],
                p[2],
            }

            camera.position = [3]f32{
                p[0],
                p[1] + camera_height,
                p[2] + CAMERA_DISTANCE,
            }
        }

        // ============================================================
        // Mouse aiming
        // ============================================================

        mouse_ray := rl.GetScreenToWorldRay(
            rl.GetMousePosition(),
            camera,
        )

        // Intersect mouse ray with ground plane Y = 0
        if mouse_ray.direction[1] < -0.0001 {
            hit_t :=
                -FLOOR_Y +
                mouse_ray.position[1]

            hit_t /= -mouse_ray.direction[1]

            mouse_world := [3]f32{
                mouse_ray.position[0] +
                    mouse_ray.direction[0] * hit_t,

                FLOOR_Y,

                mouse_ray.position[2] +
                    mouse_ray.direction[2] * hit_t,
            }

            for player_transform in player_transforms {
                dir_x :=
                    mouse_world[0] -
                    player_transform.position[0]

                dir_z :=
                    mouse_world[2] -
                    player_transform.position[2]

                if dir_x * dir_x + dir_z * dir_z > 0.001 {
                    angle :=
                        math.atan2(
                            dir_x,
                            dir_z,
                        )

                    player_transform.rotation_y =
                        math.to_degrees(angle) +
                        MODEL_YAW_OFFSET
                }
            }
        }

		// ========================================================
		// Render
		// ========================================================

		rl.BeginDrawing()
		rl.ClearBackground(rl.SKYBLUE)

		rl.BeginMode3D(camera)


		// --------------------------------------------------------
		// Render model entities
		// --------------------------------------------------------

		model_transforms := ecs.slice(&model_view, Transform)
		model_renderers  := ecs.slice(&model_view, Model_Renderer)

		for i in 0..<len(model_transforms) {
			t := model_transforms[i]
			r := model_renderers[i]

			rl.DrawModelEx(
            r.model^,
            t.position,

            // Rotate around Y
            [3]f32{0, 1, 0},

            t.rotation_y,

            [3]f32{
                t.scale,
                t.scale,
                t.scale,
            },

            rl.WHITE,
        )
		}


		// --------------------------------------------------------
		// Render box entities
		// --------------------------------------------------------

		box_transforms := ecs.slice(&box_view, Transform)
		box_renderers  := ecs.slice(&box_view, Box_Renderer)

		for i in 0..<len(box_transforms) {
			t := box_transforms[i]
			box := box_renderers[i]

			rl.DrawCubeV(
				t.position,
				box.size,
				box.color,
			)

			rl.DrawCubeWiresV(
				t.position,
				box.size,
				rl.DARKGRAY,
			)
		}


		rl.DrawGrid(20, 1)

		rl.EndMode3D()

		rl.DrawFPS(10, 10)

		rl.EndDrawing()
	}
}