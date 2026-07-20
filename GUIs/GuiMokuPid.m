classdef GuiMokuPid < matlab.apps.AppBase

    properties (Access = public)
        Figure                  matlab.ui.Figure
        PropGainField           matlab.ui.control.NumericEditField
        IntFreqField            matlab.ui.control.NumericEditField
        IntSatField             matlab.ui.control.NumericEditField
        AcqPropGainField        matlab.ui.control.NumericEditField
        AcqIntFreqField         matlab.ui.control.NumericEditField
        AcqIntSatField          matlab.ui.control.NumericEditField
        AcqDurationField        matlab.ui.control.NumericEditField
        VoltageLimiterCheck     matlab.ui.control.CheckBox
        LowLimitField           matlab.ui.control.NumericEditField
        HighLimitField          matlab.ui.control.NumericEditField
        SineAmpField            matlab.ui.control.NumericEditField
        SineOffsetField         matlab.ui.control.NumericEditField
        SineFreqField           matlab.ui.control.NumericEditField
        SigGenButton            matlab.ui.control.Button
        ApplyButton             matlab.ui.control.Button
        FreezeButton            matlab.ui.control.Button
        AutotuneButton          matlab.ui.control.Button
        AutotuneGatedButton     matlab.ui.control.Button
        ShutterButton           matlab.ui.control.Button
        StatusLamp              matlab.ui.control.Lamp
        StatusLabel             matlab.ui.control.Label
    end

    properties (Access = public)
        % Handle to MokuPIDController — set externally after construction.
        % Becomes empty while the Waveform Generator is loaded instead.
        MokuPid = []

        % Linear control matrix gain for channel 1, used to restore PID
        % after manual unfreeze. Must match MOKU_GAIN1 in the startup script.
        CtrlGain1 = -1

        % Moku:Go IP address. Required for swapping between PID and
        % Waveform Generator instruments. Set externally after construction.
        moku_ip = ''

        % Optional handle to the owning MyZiRingdown instance. If set, its
        % MokuPid property is kept in sync when the underlying instrument
        % is swapped (PID ↔ Waveform Generator).
        Ringdown = []
    end

    properties (Access = private)
        is_frozen        = false
        sig_gen_on       = false
        MokuWaveGen      = []
        is_autotuning    = false   % true while an autotune routine runs
        abort_requested  = false   % set by clicking a button mid-autotune
        shutter_cycling  = false   % true while the Shutter button is cycling
        shutter_is_open  = false   % current state within the cycle
        shutter_prev_acq = false   % Ringdown.enable_acq to restore afterwards
        ShutterTimer     = []      % repeating timer driving the cycle
    end

    properties (Access = public)
        % Shutter open/dark half-period (s) for the manual Shutter cycle.
        shutter_period = 5
    end

    methods (Access = private)

        function createComponents(app)
            app.Figure = uifigure('Visible', 'off');
            app.Figure.Position = [100 100 320 620];
            app.Figure.Name = 'Moku:Go PID';
            app.Figure.Resize = 'off';
            app.Figure.CloseRequestFcn = createCallbackFcn(app, @FigureCloseRequest, true);

            % --- Section: PID Parameters ---
            uilabel(app.Figure, ...
                'Text',       'PID Parameters', ...
                'FontWeight', 'bold', ...
                'Position',   [20 583 150 22]);

            app.AutotuneButton = uibutton(app.Figure, 'push', ...
                'Text',             'Autotune', ...
                'Position',         [185 582 115 24], ...
                'Tooltip',          ['Conservatively ramp the proportional ', ...
                    'gain to the onset of peaking (Ziegler-Nichols ultimate ', ...
                    'gain), then set P ~6 dB below it. Integrator crossover ', ...
                    'and saturation are left unchanged -- only P tracks ', ...
                    'optical-power changes. Click again to abort.'], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @AutotuneButtonPushed, true));

            uilabel(app.Figure, 'Text', 'Proportional gain (dB)', 'Position', [20 553 160 22]);
            app.PropGainField = uieditfield(app.Figure, 'numeric', ...
                'Value',    -30, ...
                'Limits',   [-60 60], ...
                'Position', [190 553 110 22]);

            uilabel(app.Figure, 'Text', 'Int. crossover (Hz)', 'Position', [20 523 160 22]);
            app.IntFreqField = uieditfield(app.Figure, 'numeric', ...
                'Value',    800, ...
                'Limits',   [0 Inf], ...
                'Position', [190 523 110 22]);

            uilabel(app.Figure, 'Text', 'Int. saturation (dB)', 'Position', [20 493 160 22]);
            app.IntSatField = uieditfield(app.Figure, 'numeric', ...
                'Value',    10, ...
                'Limits',   [-60 60], ...
                'Position', [190 493 110 22]);

            % --- Section: Gated Ringdown Settings ---
            uilabel(app.Figure, ...
                'Text',       'Gated Ringdown Settings', ...
                'FontWeight', 'bold', ...
                'Position',   [20 456 150 22]);

            app.AutotuneGatedButton = uibutton(app.Figure, 'push', ...
                'Text',             'Autotune Gated', ...
                'Position',         [175 455 125 24], ...
                'Tooltip',          ['Cycle the shutter a few times and find ', ...
                    'the acquisition proportional gain that re-locks the ', ...
                    'fringe fastest without over-kicking the mirror, aiming ', ...
                    'below the Acq. duration. Reports the mechanical shutter ', ...
                    'latency (the floor on re-lock). Requires the Ringdown ', ...
                    'instrument. Click again to abort.'], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @AutotuneGatedButtonPushed, true));

            uilabel(app.Figure, 'Text', 'Acq. prop. gain (dB)', 'Position', [20 426 160 22]);
            app.AcqPropGainField = uieditfield(app.Figure, 'numeric', ...
                'Value',    -20, ...
                'Limits',   [-60 60], ...
                'Position', [190 426 110 22]);

            uilabel(app.Figure, 'Text', 'Acq. int. crossover (Hz)', 'Position', [20 396 160 22]);
            app.AcqIntFreqField = uieditfield(app.Figure, 'numeric', ...
                'Value',    50, ...
                'Limits',   [0 Inf], ...
                'Position', [190 396 110 22]);

            uilabel(app.Figure, 'Text', 'Acq. int. saturation (dB)', 'Position', [20 366 160 22]);
            app.AcqIntSatField = uieditfield(app.Figure, 'numeric', ...
                'Value',    10, ...
                'Limits',   [-60 60], ...
                'Position', [190 366 110 22]);

            uilabel(app.Figure, 'Text', 'Acq. duration (s)', 'Position', [20 336 160 22]);
            app.AcqDurationField = uieditfield(app.Figure, 'numeric', ...
                'Value',    0.5, ...
                'Limits',   [0 Inf], ...
                'Position', [190 336 110 22]);

            % --- Shutter cycle test button (drives the real gated sequence) ---
            app.ShutterButton = uibutton(app.Figure, 'push', ...
                'Text',             'Shutter', ...
                'Position',         [175 296 125 26], ...
                'Tooltip',          ['Cycle the shutter open/dark on a fixed ', ...
                    'period (default 5 s each) using the real gated sequence ', ...
                    '(freeze while dark; acquisition params + soft-start to ', ...
                    'steady on open), so you can watch on a scope whether the ', ...
                    'lock rings after the acquisition window. Edit the Gated ', ...
                    'fields live between cycles. Requires the Ringdown ', ...
                    'instrument. Click again to stop (leaves shutter open, ', ...
                    'steady params).'], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @ShutterButtonPushed, true));

            % --- Section: Voltage Limiter ---
            app.VoltageLimiterCheck = uicheckbox(app.Figure, ...
                'Text',     'Voltage limiter', ...
                'Value',    false, ...
                'Position', [20 299 150 22]);

            uilabel(app.Figure, 'Text', 'Low (V)',  'Position', [20  269 55 22]);
            app.LowLimitField = uieditfield(app.Figure, 'numeric', ...
                'Value',    -5, ...
                'Limits',   [-5 5], ...
                'Position', [78 269 82 22]);

            uilabel(app.Figure, 'Text', 'High (V)', 'Position', [175 269 55 22]);
            app.HighLimitField = uieditfield(app.Figure, 'numeric', ...
                'Value',    5, ...
                'Limits',   [-5 5], ...
                'Position', [233 269 77 22]);

            % --- Section: Signal Generator ---
            uilabel(app.Figure, ...
                'Text',       'Signal Generator', ...
                'FontWeight', 'bold', ...
                'Position',   [20 232 280 22]);

            uilabel(app.Figure, 'Text', 'Amplitude (Vpp)', 'Position', [20 202 160 22]);
            app.SineAmpField = uieditfield(app.Figure, 'numeric', ...
                'Value',    5, ...
                'Limits',   [4e-3 10], ...
                'Position', [190 202 110 22]);

            uilabel(app.Figure, 'Text', 'Offset (V)', 'Position', [20 172 160 22]);
            app.SineOffsetField = uieditfield(app.Figure, 'numeric', ...
                'Value',    0, ...
                'Limits',   [-5 5], ...
                'Position', [190 172 110 22]);

            uilabel(app.Figure, 'Text', 'Frequency (Hz)', 'Position', [20 142 160 22]);
            app.SineFreqField = uieditfield(app.Figure, 'numeric', ...
                'Value',    50, ...
                'Limits',   [1e-3 20e6], ...
                'Position', [190 142 110 22]);

            app.SigGenButton = uibutton(app.Figure, 'push', ...
                'Text',             'Start signal generator', ...
                'Position',         [20 112 280 26], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @SigGenButtonPushed, true));

            % --- Apply / Freeze buttons ---
            app.ApplyButton = uibutton(app.Figure, 'push', ...
                'Text',             'Apply', ...
                'Position',         [20 70 130 30], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @ApplyButtonPushed, true));

            app.FreezeButton = uibutton(app.Figure, 'push', ...
                'Text',             'Freeze', ...
                'Position',         [170 70 130 30], ...
                'ButtonPushedFcn',  createCallbackFcn(app, @FreezeButtonPushed, true));

            % --- Status lamp + label ---
            app.StatusLamp = uilamp(app.Figure, ...
                'Position', [20 36 22 22], ...
                'Color',    [0.5 0.5 0.5]);

            app.StatusLabel = uilabel(app.Figure, ...
                'Text',         'Not connected', ...
                'FontColor',    [0.5 0.5 0.5], ...
                'FontWeight',   'bold', ...
                'Position',     [50 36 250 22]);

            app.Figure.Visible = 'on';
        end

        function updateStatus(app)
            pid_connected = ~isempty(app.MokuPid) && isvalid(app.MokuPid);
            siggen_on     = app.sig_gen_on && ~isempty(app.MokuWaveGen) ...
                            && isvalid(app.MokuWaveGen);

            % PID-related controls
            pidEnable = onoff(pid_connected && ~siggen_on);
            app.PropGainField.Enable      = pidEnable;
            app.IntFreqField.Enable       = pidEnable;
            app.IntSatField.Enable        = pidEnable;
            app.AcqPropGainField.Enable   = pidEnable;
            app.AcqIntFreqField.Enable    = pidEnable;
            app.AcqIntSatField.Enable     = pidEnable;
            app.AcqDurationField.Enable   = pidEnable;
            app.VoltageLimiterCheck.Enable = onoff(pid_connected && ~siggen_on && ~app.is_frozen);
            app.LowLimitField.Enable      = app.VoltageLimiterCheck.Enable;
            app.HighLimitField.Enable     = app.VoltageLimiterCheck.Enable;
            app.ApplyButton.Enable        = onoff(pid_connected && ~siggen_on && ~app.is_frozen && ~app.shutter_cycling);
            app.FreezeButton.Enable       = onoff(pid_connected && ~siggen_on && ~app.shutter_cycling);

            % Autotune buttons: available only with a live PID, not while the
            % signal generator is loaded, frozen, autotuning, or shutter-cycling.
            tuneReady = pid_connected && ~siggen_on && ~app.is_frozen ...
                        && ~app.is_autotuning && ~app.shutter_cycling;
            app.AutotuneButton.Enable      = onoff(tuneReady);
            app.AutotuneButton.Text        = 'Autotune';
            ringdown_ok = ~isempty(app.Ringdown) && isvalid(app.Ringdown);
            app.AutotuneGatedButton.Enable = onoff(tuneReady && ringdown_ok);
            app.AutotuneGatedButton.Text   = 'Autotune Gated';

            % Shutter cycle button: needs the Ringdown (shutter owner); stays
            % enabled while cycling so it can be pressed again to stop.
            shutterReady = pid_connected && ~siggen_on && ~app.is_frozen ...
                           && ~app.is_autotuning && ringdown_ok;
            app.ShutterButton.Enable = onoff(shutterReady || app.shutter_cycling);
            if app.shutter_cycling
                app.ShutterButton.Text = 'Stop Shutter';
            else
                app.ShutterButton.Text = 'Shutter';
            end

            % Signal-generator controls
            sgFieldsEnable = onoff(~siggen_on);   % editable only when idle
            app.SineAmpField.Enable    = sgFieldsEnable;
            app.SineOffsetField.Enable = sgFieldsEnable;
            app.SineFreqField.Enable   = sgFieldsEnable;

            sgBtnEnable = onoff((pid_connected || siggen_on) && ~isempty(app.moku_ip) ...
                                && ~app.shutter_cycling);
            app.SigGenButton.Enable = sgBtnEnable;
            if siggen_on
                app.SigGenButton.Text = 'Stop signal generator (re-lock)';
            else
                app.SigGenButton.Text = 'Start signal generator';
            end

            % Status lamp + label
            if siggen_on
                app.StatusLamp.Color    = [0.85 0.20 0.20];   % red
                app.StatusLabel.Text    = 'Unlocked — signal generator on';
                app.StatusLabel.FontColor = [0.85 0.20 0.20];
                app.FreezeButton.Text   = 'Freeze';
            elseif ~pid_connected
                app.StatusLamp.Color    = [0.5 0.5 0.5];      % grey
                app.StatusLabel.Text    = 'Not connected';
                app.StatusLabel.FontColor = [0.5 0.5 0.5];
                app.FreezeButton.Text   = 'Freeze';
            elseif app.shutter_cycling
                app.StatusLamp.Color    = [0.20 0.60 0.75];   % cyan = cycling
                app.StatusLabel.Text    = 'Shutter cycling';
                app.StatusLabel.FontColor = [0.15 0.45 0.55];
                app.FreezeButton.Text   = 'Freeze';
            elseif app.is_frozen
                app.StatusLamp.Color    = [0.95 0.65 0.10];   % orange
                app.StatusLabel.Text    = 'Frozen — PID held';
                app.StatusLabel.FontColor = [0.85 0.50 0.10];
                app.FreezeButton.Text   = 'Unfreeze';
            else
                app.StatusLamp.Color    = [0.17 0.65 0.30];   % green
                app.StatusLabel.Text    = 'Locked — PID active';
                app.StatusLabel.FontColor = [0.17 0.51 0.34];
                app.FreezeButton.Text   = 'Freeze';
            end

            function s = onoff(tf)
                if tf, s = 'on'; else, s = 'off'; end
            end
        end
    end

    methods (Access = private)

        function ApplyButtonPushed(app, ~)
            if isempty(app.MokuPid) || ~isvalid(app.MokuPid)
                return
            end
            try
                app.MokuPid.set_by_frequency(1, ...
                    'prop_gain',      app.PropGainField.Value, ...
                    'int_crossover',  app.IntFreqField.Value, ...
                    'int_saturation', app.IntSatField.Value);
            catch ME
                uialert(app.Figure, ME.message, 'Error applying PID params', 'Icon', 'error');
                return
            end
            try
                app.MokuPid.set_output_limit(1, ...
                    'enable',      app.VoltageLimiterCheck.Value, ...
                    'low_limit',   app.LowLimitField.Value, ...
                    'high_limit',  app.HighLimitField.Value);
            catch ME
                uialert(app.Figure, ME.message, 'Error applying output limits', 'Icon', 'error');
            end
        end

        function FreezeButtonPushed(app, ~)
            if isempty(app.MokuPid) || ~isvalid(app.MokuPid)
                return
            end
            try
                if app.is_frozen
                    app.MokuPid.set_control_matrix(1, app.CtrlGain1, 0);
                    app.is_frozen = false;
                else
                    app.MokuPid.set_control_matrix(1, 0, 0);
                    app.is_frozen = true;
                end
            catch ME
                uialert(app.Figure, ME.message, 'Error', 'Icon', 'error');
            end
            updateStatus(app);
        end

        function SigGenButtonPushed(app, ~)
            if isempty(app.moku_ip)
                uialert(app.Figure, ...
                    'moku_ip is not set on this GUI; cannot swap instruments.', ...
                    'Signal generator', 'Icon', 'error');
                return
            end

            % Disable button during the swap (takes seconds)
            app.SigGenButton.Enable = 'off';
            drawnow

            if app.sig_gen_on
                % --- Switch back to PID Controller ---
                try
                    if ~isempty(app.MokuWaveGen) && isvalid(app.MokuWaveGen)
                        try, app.MokuWaveGen.generate_waveform(1, 'Off'); catch, end
                        try, app.MokuWaveGen.relinquish_ownership(); catch, end
                        delete(app.MokuWaveGen);
                    end
                    app.MokuWaveGen = [];

                    m = MokuPIDController(app.moku_ip, force_connect=true);
                    m.set_control_matrix(1, app.CtrlGain1, 0);
                    m.enable_input(1, true);
                    m.enable_output(1, true, true);
                    % Apply current GUI PID parameters
                    try
                        m.set_by_frequency(1, ...
                            'prop_gain',      app.PropGainField.Value, ...
                            'int_crossover',  app.IntFreqField.Value, ...
                            'int_saturation', app.IntSatField.Value);
                    catch
                    end

                    app.MokuPid    = m;
                    app.sig_gen_on = false;
                    app.is_frozen  = false;
                    if ~isempty(app.Ringdown) && isvalid(app.Ringdown)
                        app.Ringdown.MokuPid = m;
                    end
                catch ME
                    uialert(app.Figure, ME.message, ...
                        'Error switching back to PID', 'Icon', 'error');
                end
            else
                % --- Switch to Waveform Generator ---
                try
                    if ~isempty(app.MokuPid) && isvalid(app.MokuPid)
                        try, app.MokuPid.relinquish_ownership(); catch, end
                        delete(app.MokuPid);
                    end
                    app.MokuPid = [];
                    if ~isempty(app.Ringdown) && isvalid(app.Ringdown)
                        app.Ringdown.MokuPid = [];
                    end

                    wg = MokuWaveformGenerator(app.moku_ip, true);
                    wg.generate_waveform(1, 'Sine', ...
                        'amplitude', app.SineAmpField.Value, ...
                        'offset',    app.SineOffsetField.Value, ...
                        'frequency', app.SineFreqField.Value);

                    app.MokuWaveGen = wg;
                    app.sig_gen_on  = true;
                catch ME
                    uialert(app.Figure, ME.message, ...
                        'Error starting signal generator', 'Icon', 'error');
                end
            end

            updateStatus(app);
        end

        function AutotuneButtonPushed(app, ~)
            % Second click while running = abort request.
            if app.is_autotuning
                app.abort_requested = true;
                return
            end
            if isempty(app.MokuPid) || ~isvalid(app.MokuPid)
                return
            end

            app.is_autotuning   = true;
            app.abort_requested = false;
            setAutotuneBusy(app, true, app.AutotuneButton);

            p0 = app.PropGainField.Value;
            try
                res = autotunePidGain(app.MokuPid, ...
                    'int_crossover',  app.IntFreqField.Value, ...
                    'int_saturation', app.IntSatField.Value, ...
                    'start_gain_dB',  max(-60, p0 - 20), ...
                    'max_gain_dB',    min(60, p0 + 20), ...
                    'progress_fcn',   @(s) tuneStatus(app, s), ...
                    'abort_fcn',      @() tuneAbort(app));
            catch ME
                res = struct('success', false, 'message', ME.message);
            end

            if isfield(res, 'success') && res.success
                app.PropGainField.Value = res.prop_gain_dB;
                try
                    app.MokuPid.set_by_frequency(1, ...
                        'prop_gain',      res.prop_gain_dB, ...
                        'int_crossover',  app.IntFreqField.Value, ...
                        'int_saturation', app.IntSatField.Value);
                catch
                end
                uialert(app.Figure, res.message, 'Autotune complete', 'Icon', 'info');
            else
                uialert(app.Figure, res.message, 'Autotune', 'Icon', 'warning');
            end

            app.is_autotuning = false;
            setAutotuneBusy(app, false, app.AutotuneButton);
            updateStatus(app);
        end

        function AutotuneGatedButtonPushed(app, ~)
            % Second click while running = abort request.
            if app.is_autotuning
                app.abort_requested = true;
                return
            end
            if isempty(app.MokuPid) || ~isvalid(app.MokuPid)
                return
            end
            if isempty(app.Ringdown) || ~isvalid(app.Ringdown)
                uialert(app.Figure, ['Gated autotune needs the Ringdown ', ...
                    'instrument (it owns the shutter / aux output). Launch ', ...
                    'via startup_gated_ringdown first.'], ...
                    'Autotune Gated', 'Icon', 'warning');
                return
            end
            if isprop(app.Ringdown, 'recording') && app.Ringdown.recording
                uialert(app.Figure, ['A ringdown is currently recording. Stop ', ...
                    'acquisition before autotuning the gated re-lock.'], ...
                    'Autotune Gated', 'Icon', 'warning');
                return
            end

            app.is_autotuning   = true;
            app.abort_requested = false;
            setAutotuneBusy(app, true, app.AutotuneGatedButton);

            % Suspend MFLI ringdown triggering so the real gated timers do
            % not fire and fight this routine; restore afterwards.
            had_acq = false;
            try
                had_acq = app.Ringdown.enable_acq;
                app.Ringdown.enable_acq = false;
            catch
            end

            g0 = app.AcqPropGainField.Value;
            try
                res = autotuneGatedRelock(app.MokuPid, app.Ringdown, ...
                    'ctrl_gain1',            app.CtrlGain1, ...
                    'ctrl_gain2',            0, ...
                    'int_crossover',         app.AcqIntFreqField.Value, ...
                    'int_saturation',        app.AcqIntSatField.Value, ...
                    'steady_prop_gain',      app.PropGainField.Value, ...
                    'steady_int_crossover',  app.IntFreqField.Value, ...
                    'steady_int_saturation', app.IntSatField.Value, ...
                    'acq_duration',          app.AcqDurationField.Value, ...
                    'gain_list',             max(-60, g0 - 9):3:min(60, g0 + 18), ...
                    'progress_fcn',          @(s) tuneStatus(app, s), ...
                    'abort_fcn',             @() tuneAbort(app));
            catch ME
                res = struct('success', false, 'message', ME.message);
            end

            if isfield(res, 'success') && res.success
                app.AcqPropGainField.Value = res.acq_prop_gain_dB;
                uialert(app.Figure, res.message, 'Autotune Gated complete', 'Icon', 'info');
            else
                uialert(app.Figure, res.message, 'Autotune Gated', 'Icon', 'warning');
            end

            % The helper leaves the acquisition gain applied; restore the
            % steady-state PID parameters and the previous triggering state.
            try
                app.MokuPid.set_by_frequency(1, ...
                    'prop_gain',      app.PropGainField.Value, ...
                    'int_crossover',  app.IntFreqField.Value, ...
                    'int_saturation', app.IntSatField.Value);
                app.MokuPid.set_control_matrix(1, app.CtrlGain1, 0);
            catch
            end
            try, app.Ringdown.enable_acq = had_acq; catch, end

            app.is_autotuning = false;
            setAutotuneBusy(app, false, app.AutotuneGatedButton);
            updateStatus(app);
        end

        % Disable the controls during an autotune and turn the active button
        % into an Abort control. Re-enabling is left to updateStatus().
        function setAutotuneBusy(app, busy, activeBtn)
            ctrls = {app.PropGainField, app.IntFreqField, app.IntSatField, ...
                app.AcqPropGainField, app.AcqIntFreqField, app.AcqIntSatField, ...
                app.AcqDurationField, app.VoltageLimiterCheck, app.LowLimitField, ...
                app.HighLimitField, app.SineAmpField, app.SineOffsetField, ...
                app.SineFreqField, app.SigGenButton, app.ApplyButton, ...
                app.FreezeButton};
            if busy
                for i = 1:numel(ctrls)
                    ctrls{i}.Enable = 'off';
                end
                app.AutotuneButton.Enable      = 'off';
                app.AutotuneGatedButton.Enable = 'off';
                app.ShutterButton.Enable       = 'off';
                activeBtn.Enable = 'on';       % keep the active button as Abort
                activeBtn.Text   = 'Abort';
                app.StatusLamp.Color = [0.20 0.40 0.85];   % blue = working
                drawnow
            else
                app.AutotuneButton.Text      = 'Autotune';
                app.AutotuneGatedButton.Text = 'Autotune Gated';
            end
        end

        function tuneStatus(app, str)
            app.StatusLabel.Text      = str;
            app.StatusLabel.FontColor = [0.20 0.40 0.85];
            drawnow limitrate
        end

        function tf = tuneAbort(app)
            drawnow;   % process queued Abort clicks so the flag can be set
            tf = app.abort_requested;
        end

        function ShutterButtonPushed(app, ~)
            % Second click = stop the cycle.
            if app.shutter_cycling
                stopShutterCycle(app);
                return
            end
            if isempty(app.MokuPid) || ~isvalid(app.MokuPid)
                return
            end
            if isempty(app.Ringdown) || ~isvalid(app.Ringdown)
                uialert(app.Figure, ['The Shutter cycle needs the Ringdown ', ...
                    'instrument (it owns the shutter / aux output). Launch ', ...
                    'via startup_gated_ringdown first.'], ...
                    'Shutter', 'Icon', 'warning');
                return
            end
            if isprop(app.Ringdown, 'recording') && app.Ringdown.recording
                uialert(app.Figure, ['A ringdown is currently recording. Stop ', ...
                    'acquisition before running the manual shutter cycle.'], ...
                    'Shutter', 'Icon', 'warning');
                return
            end

            % Suspend MFLI ringdown triggering so a real trigger cannot start
            % its own aux-out timers and fight this manual cycle.
            app.shutter_prev_acq = false;
            try
                app.shutter_prev_acq = app.Ringdown.enable_acq;
                app.Ringdown.enable_acq = false;
            catch
            end

            app.shutter_cycling = true;
            app.shutter_is_open = false;

            % Start in the dark (freeze), so the first open a half-period
            % later is a genuine dark->open re-lock; the repeating timer then
            % toggles every shutter_period seconds.
            try
                app.Ringdown.auxOutOffTimerCallback([], []);
            catch ME
                app.shutter_cycling = false;
                try, app.Ringdown.enable_acq = app.shutter_prev_acq; catch, end
                uialert(app.Figure, ME.message, 'Shutter', 'Icon', 'error');
                updateStatus(app);
                return
            end

            t = timer('ExecutionMode', 'fixedSpacing', ...
                'Period',   app.shutter_period, ...
                'BusyMode', 'drop', ...
                'TimerFcn', @(~,~) shutterTimerCallback(app));
            app.ShutterTimer = t;
            start(t);

            updateStatus(app);
            app.StatusLamp.Color      = [0.30 0.30 0.30];
            app.StatusLabel.Text      = 'Shutter cycling — DARK';
            app.StatusLabel.FontColor = [0.40 0.40 0.40];
        end

        function shutterTimerCallback(app)
            if ~app.shutter_cycling
                return
            end
            if isempty(app.Ringdown) || ~isvalid(app.Ringdown)
                stopShutterCycle(app);
                return
            end
            app.shutter_is_open = ~app.shutter_is_open;
            try
                if app.shutter_is_open
                    app.Ringdown.auxOutOnTimerCallback([], []);
                    app.StatusLamp.Color      = [0.17 0.65 0.30];   % green
                    app.StatusLabel.Text      = 'Shutter cycling — OPEN';
                    app.StatusLabel.FontColor = [0.17 0.51 0.34];
                else
                    app.Ringdown.auxOutOffTimerCallback([], []);
                    app.StatusLamp.Color      = [0.30 0.30 0.30];   % dark
                    app.StatusLabel.Text      = 'Shutter cycling — DARK';
                    app.StatusLabel.FontColor = [0.40 0.40 0.40];
                end
            catch ME
                uialert(app.Figure, ME.message, 'Shutter', 'Icon', 'error');
                stopShutterCycle(app);
            end
        end

        function stopShutterCycle(app)
            if ~isempty(app.ShutterTimer) && isvalid(app.ShutterTimer)
                try, stop(app.ShutterTimer);   catch, end
                try, delete(app.ShutterTimer); catch, end
            end
            app.ShutterTimer    = [];
            app.shutter_cycling = false;

            % Leave the lock in the normal state: shutter open, steady params.
            try
                if ~isempty(app.Ringdown) && isvalid(app.Ringdown)
                    app.Ringdown.aux_out_on = true;
                end
                if ~isempty(app.MokuPid) && isvalid(app.MokuPid)
                    app.MokuPid.set_by_frequency(1, ...
                        'prop_gain',      app.PropGainField.Value, ...
                        'int_crossover',  app.IntFreqField.Value, ...
                        'int_saturation', app.IntSatField.Value);
                    app.MokuPid.set_control_matrix(1, app.CtrlGain1, 0);
                end
            catch
            end
            try
                if ~isempty(app.Ringdown) && isvalid(app.Ringdown)
                    app.Ringdown.enable_acq = app.shutter_prev_acq;
                end
            catch
            end

            updateStatus(app);
        end

        function FigureCloseRequest(app, ~)
            % Do not tear the app down while an autotune is running; ask it
            % to abort and let the routine unwind first.
            if app.is_autotuning
                app.abort_requested = true;
                uialert(app.Figure, ['An autotune is in progress. It has ', ...
                    'been asked to stop; close the window again once it ', ...
                    'finishes.'], 'Autotune running', 'Icon', 'warning');
                return
            end
            if app.shutter_cycling
                stopShutterCycle(app);   % stop the cycle, leave lock normal
            end
            try
                if ~isempty(app.MokuWaveGen) && isvalid(app.MokuWaveGen)
                    try, app.MokuWaveGen.generate_waveform(1, 'Off'); catch, end
                    try, app.MokuWaveGen.relinquish_ownership(); catch, end
                end
            catch
            end
            try
                if ~isempty(app.MokuPid) && isvalid(app.MokuPid)
                    app.MokuPid.relinquish_ownership();
                end
            catch
            end
            delete(app);
        end
    end

    methods (Access = public)

        function app = GuiMokuPid()
            createComponents(app);
            registerApp(app, app.Figure);
            updateStatus(app);
            if nargout == 0
                clear app
            end
        end

        function delete(app)
            if ~isempty(app.ShutterTimer) && isvalid(app.ShutterTimer)
                try, stop(app.ShutterTimer);   catch, end
                try, delete(app.ShutterTimer); catch, end
            end
            delete(app.Figure);
        end
    end

    methods

        function set.MokuPid(app, val)
            app.MokuPid = val;
            updateStatus(app);
        end

        function set.moku_ip(app, val)
            app.moku_ip = val;
            updateStatus(app);
        end
    end
end
