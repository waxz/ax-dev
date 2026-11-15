// The station's I/O image (the simulator's Station_1 frames).
NAMESPACE AxDev.WarehouseLine.Io

/*
#### IO map

1. control box
button: start, stop,reset
led, auto,stop,warn
errormsg

2. belt
motor command: enable, speed
motor state: state, speed

3. sensor
IR
Banner

#### Controller Main Logic
1. running state transition
idle -> running -> suspend -> stop
running -> error -> reset -> running

2. belt layout configuration
graph
link table


2. sequence start



*/



TYPE

    Station_1_Input : STRUCT
        button_1_1_1 : BOOL;
        button_1_1_2 : BOOL;
        button_1_1_3 : BOOL;
        sensor_1_1_1 : BOOL;
        button_1_2_1 : BOOL;
        button_1_2_2 : BOOL;
        button_1_2_3 : BOOL;
        button_1_3_1 : BOOL;
        button_1_3_2 : BOOL;
        button_1_3_3 : BOOL;
        sensor_1_2_1 : DWORD;
        sensor_1_3_1 : DWORD;
        clock : LINT;

 
    END_STRUCT;
END_TYPE

TYPE
    Station_1_Output : STRUCT
        led_1_1_1 : BOOL;
        led_1_1_2 : BOOL;
        led_1_1_3 : BOOL;
        led_1_2_1 : BOOL;
        led_1_2_2 : BOOL;
        led_1_2_3 : BOOL;
        led_1_3_1 : BOOL;
        led_1_3_2 : BOOL;
        led_1_3_3 : BOOL;

        belt_1_1_1: ARRAY[0..1] of REAL;
        belt_1_1_2: ARRAY[0..1] of REAL;
        belt_1_1_3: ARRAY[0..1] of REAL;
        belt_1_1_4: ARRAY[0..1] of REAL;
        belt_1_1_5: ARRAY[0..1] of REAL;
        // belt_1_1_6: ARRAY[0..1] of REAL;

        belt_1_2_1: ARRAY[0..1] of REAL;
        belt_1_2_2: ARRAY[0..1] of REAL;
        belt_1_2_3: ARRAY[0..1] of REAL;
        belt_1_2_4: ARRAY[0..1] of REAL;
        belt_1_2_5: ARRAY[0..1] of REAL;

        belt_1_3_1: ARRAY[0..1] of REAL;
        belt_1_3_2: ARRAY[0..1] of REAL;
        belt_1_3_3: ARRAY[0..1] of REAL;
        belt_1_3_4: ARRAY[0..1] of REAL;
        belt_1_3_5: ARRAY[0..1] of REAL;

    END_STRUCT;
END_TYPE

// Metric layout 1 (frame_type METRIC_LAYOUT_1 / FrameType.METRIC_LAYOUT_1 =
// 2 in tcp_framed_transport.py) - this station's periodic performance
// report, sent alongside Station_1_Output over the same TCP connection
// (see tcp_client.st). Field-for-field match of MetricLayout1 in the
// simulator's mqtt_data_exchange.py (perf.scan_time_ms/cycle_time_ms/
// fn_elapsed_us/sample_count, results.last_result_code/belt_1_velocity) -
// flattened into one STRUCT because generate_st_serde.py only supports
// elementary fields and 1-D arrays of them, not nested STRUCTs. Flattening
// changes nothing about the bytes on the wire: layout_mapping() on the
// Python side derives the exact same (ByteType, "group/name") list from
// its nested dataclass regardless of how the ST side names its one struct.
// Every field is a real measured value from this program, not synthetic
// demo data - see tcp_client.st's Run body for where each one comes from.
TYPE
    Metric_Layout1 : STRUCT
        scan_time_ms : REAL;
        cycle_time_ms : REAL;
        fn_elapsed_us : REAL;
        sample_count : UDINT;
        last_result_code : UINT;
        belt_1_velocity : ARRAY[0..1] OF REAL;
    END_STRUCT;
END_TYPE

END_NAMESPACE
