%% startup_gated_ringdown.m
%
% Startup script for gated ringdown measurements with Moku:Go PID freeze.
%
% Connects to the Moku:Go PID controller and attaches it to the
% MyZiRingdown instrument so the PID is automatically frozen while the
% shutter is closed and restored when it reopens.
%
% Run this script once before starting the DAQ. The MyZiRingdown object
% must already be running (launched via GuiZiRingdown or the DAQ).

%% --- User settings ---------------------------------------------------

MOKU_IP = '129.16.116.31';  

% Control matrix for channel 1 when PID is actively locking.
% Must match what you configure below in the PID setup section.
MOKU_GAIN1 =  -1;   % input_gain1 (your interferometer error signal)
MOKU_GAIN2 =   0;   % input_gain2 (unused)

% Set true to also toggle MFLI AUX Out 2 as a hardware timing record
% on Moku:Go Input 2 (wired externally).
ENABLE_AUX_OUT_2 = true;

%% --- Connect to Moku:Go PID ------------------------------------------

m = MokuPIDController(MOKU_IP, force_connect=true);

try
    % Configure PID channel 1 (interferometer lock)
    m.set_control_matrix(1, MOKU_GAIN1, MOKU_GAIN2);
    m.enable_input(1, true);
    m.enable_output(1, true, true);

    % Configure the PID parameters here as needed, e.g.:
    %   m.set_by_frequency(1, 'prop_gain', -5, 'int_crossover', 10);

    disp('Moku:Go PID connected and configured.')
catch ME
    m.relinquish_ownership();
    error('Moku:Go PID setup failed: %s', ME.message);
end

%% --- Attach Moku:Go to the running MyZiRingdown ----------------------

% Retrieve the MyZiRingdown instance from the Collector
C = MyCollector.instance();
instr_names = C.running_instruments;

Rd = [];
for k = 1:length(instr_names)
    Instr = getInstrument(C, instr_names{k});
    if isa(Instr, 'MyZiRingdown')
        Rd = Instr;
        break
    end
end

if isempty(Rd)
    m.relinquish_ownership();
    error(['No running MyZiRingdown found. ' ...
        'Start GuiZiRingdown before running this script.']);
end

% Attach Moku:Go handle and settings
Rd.MokuPid          = m;
Rd.moku_ctrl_gain1  = MOKU_GAIN1;
Rd.moku_ctrl_gain2  = MOKU_GAIN2;
Rd.enable_aux_out_2 = ENABLE_AUX_OUT_2;

disp('Moku:Go PID attached to MyZiRingdown.')
disp('PID will be frozen when shutter closes and restored when it reopens.')

%% --- Open PID parameter GUI ------------------------------------------

PidGui = GuiMokuPid();
PidGui.MokuPid    = m;
PidGui.CtrlGain1  = MOKU_GAIN1;

% Give MyZiRingdown a reference to the GUI so it can read the current PID
% params directly from the fields on each unfreeze.
Rd.MokuPidGui = PidGui;

%% --- Cleanup (run manually when done) --------------------------------
% To disconnect cleanly at the end of the session:
%
%   m.relinquish_ownership();
