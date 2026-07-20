classdef GuiZiBrownian < matlab.apps.AppBase
% Live display and control for MyZiBrownian recordings.
%
% Styled after GuiMokuPid: a control strip on the left (record time,
% demodulator settings, a Record/Stop button and a status lamp) and the
% plots on the right - X vs Y phase-space path (square) with X(t) and Y(t)
% stacked to its left. The plots update live while recording and the
% quadrature means are reported in the status bar when a record finishes.

    properties (Access = public)
        Figure              matlab.ui.Figure

        RecordTimeField     matlab.ui.control.NumericEditField
        SamplingRateField   matlab.ui.control.NumericEditField
        DemodFreqField      matlab.ui.control.NumericEditField
        BandwidthField      matlab.ui.control.NumericEditField
        RecordButton        matlab.ui.control.Button
        StatusLamp          matlab.ui.control.Lamp
        StatusLabel         matlab.ui.control.Label

        AxXt                matlab.ui.control.UIAxes   % X(t), top-left
        AxYt                matlab.ui.control.UIAxes   % Y(t), bottom-left
        AxPs                matlab.ui.control.UIAxes   % X vs Y, right
    end

    properties (Access = public)

        % Handle to the MyZiBrownian instrument this GUI displays
        Instrument = []
    end

    properties (Access = private)

        % Plot line handles, created once and updated in place for speed
        LnXt
        LnYt
        LnPs
        MeanPt     % marker for the mean in phase space

        % Listeners on the instrument, deleted with the app
        Listeners = {}

        % Maximum number of points drawn per axes (display decimation only;
        % the full-resolution data is kept in the instrument)
        max_display_pts = 4000
    end

    methods (Access = private)

        function createComponents(app)
            app.Figure = uifigure('Visible', 'off');
            app.Figure.Position = [100 100 1080 540];
            app.Figure.Name = 'Zi Brownian motion';
            app.Figure.Resize = 'off';
            app.Figure.CloseRequestFcn = ...
                createCallbackFcn(app, @FigureCloseRequest, true);

            % --- Control strip (left) ------------------------------------
            uilabel(app.Figure, ...
                'Text',       'Brownian motion', ...
                'FontWeight', 'bold', ...
                'FontSize',   15, ...
                'Position',   [20 505 230 24]);

            uilabel(app.Figure, ...
                'Text',       'Acquisition', ...
                'FontWeight', 'bold', ...
                'Position',   [20 472 230 22]);

            uilabel(app.Figure, 'Text', 'Record time (s)', ...
                'Position', [20 442 135 22]);
            app.RecordTimeField = uieditfield(app.Figure, 'numeric', ...
                'Value',    10, ...
                'Limits',   [1e-3 Inf], ...
                'ValueDisplayFormat', '%.4g', ...
                'Position', [160 442 90 22]);

            uilabel(app.Figure, 'Text', 'Sampling rate (Sa/s)', ...
                'Position', [20 412 135 22]);
            app.SamplingRateField = uieditfield(app.Figure, 'numeric', ...
                'Limits',   [0 Inf], ...
                'ValueDisplayFormat', '%.0f', ...
                'ValueChangedFcn', createCallbackFcn(app, ...
                    @SamplingRateChanged, true), ...
                'Position', [160 412 90 22]);

            uilabel(app.Figure, 'Text', 'Demod. freq (Hz)', ...
                'Position', [20 382 135 22]);
            app.DemodFreqField = uieditfield(app.Figure, 'numeric', ...
                'Limits',   [0 Inf], ...
                'ValueDisplayFormat', '%.6g', ...
                'ValueChangedFcn', createCallbackFcn(app, ...
                    @DemodFreqChanged, true), ...
                'Position', [160 382 90 22]);

            uilabel(app.Figure, 'Text', 'Bandwidth (Hz)', ...
                'Position', [20 352 135 22]);
            app.BandwidthField = uieditfield(app.Figure, 'numeric', ...
                'Limits',   [0 Inf], ...
                'ValueDisplayFormat', '%.4g', ...
                'ValueChangedFcn', createCallbackFcn(app, ...
                    @BandwidthChanged, true), ...
                'Position', [160 352 90 22]);

            app.RecordButton = uibutton(app.Figure, 'push', ...
                'Text',            'Record', ...
                'FontWeight',      'bold', ...
                'Position',        [20 305 230 34], ...
                'ButtonPushedFcn', createCallbackFcn(app, ...
                    @RecordButtonPushed, true));

            app.StatusLamp = uilamp(app.Figure, ...
                'Position', [20 40 22 22], ...
                'Color',    [0.5 0.5 0.5]);

            app.StatusLabel = uilabel(app.Figure, ...
                'Text',       'Idle', ...
                'FontWeight', 'bold', ...
                'FontColor',  [0.4 0.4 0.4], ...
                'Position',   [50 32 200 40]);

            % --- Plots (right) -------------------------------------------
            % X(t) top-left, Y(t) bottom-left (two rectangles whose combined
            % height matches the phase-space square side).
            app.AxXt = uiaxes(app.Figure, 'Position', [300 285 250 215]);
            xlabel(app.AxXt, 'Time (s)');
            ylabel(app.AxXt, 'X (V)');
            grid(app.AxXt, 'on');

            app.AxYt = uiaxes(app.Figure, 'Position', [300 45 250 215]);
            xlabel(app.AxYt, 'Time (s)');
            ylabel(app.AxYt, 'Y (V)');
            grid(app.AxYt, 'on');

            % X vs Y phase-space path (square)
            app.AxPs = uiaxes(app.Figure, 'Position', [590 45 460 460]);
            xlabel(app.AxPs, 'X (V)');
            ylabel(app.AxPs, 'Y (V)');
            title(app.AxPs, 'Phase space');
            grid(app.AxPs, 'on');
            pbaspect(app.AxPs, [1 1 1]);

            % Create the (empty) line objects once
            app.LnXt = plot(app.AxXt, NaN, NaN);
            app.LnYt = plot(app.AxYt, NaN, NaN);
            app.LnPs = plot(app.AxPs, NaN, NaN, '-');

            hold(app.AxPs, 'on');
            app.MeanPt = plot(app.AxPs, NaN, NaN, 'o', ...
                'MarkerSize', 7, 'MarkerFaceColor', 'r', ...
                'MarkerEdgeColor', 'r');
            hold(app.AxPs, 'off');

            app.Figure.Visible = 'on';
        end

        % Populate the setting fields from the instrument's current values
        function refreshFields(app)
            if isempty(app.Instrument) || ~isvalid(app.Instrument)
                return
            end

            app.RecordTimeField.Value = app.Instrument.record_time;

            % Command properties may be 0 before the first sync / when the
            % device is offline; guard each readout.
            trySet(app, app.SamplingRateField, 'demod_rate');
            trySet(app, app.DemodFreqField,    'meas_osc_freq');
            trySet(app, app.BandwidthField,    'lowpass_bw');
        end

        function trySet(app, Field, prop)
            try
                v = app.Instrument.(prop);
                if isnumeric(v) && isscalar(v) && v >= 0
                    Field.Value = v;
                end
            catch
            end
        end

        % Write a field value to a device property and read it back
        function applyDeviceField(app, Field, prop)
            if isempty(app.Instrument) || ~isvalid(app.Instrument)
                return
            end
            try
                app.Instrument.(prop) = Field.Value;
            catch ME
                uialert(app.Figure, ME.message, ...
                    'Could not apply setting', 'Icon', 'error');
            end
            trySet(app, Field, prop);   % read back the (possibly rounded) value
        end

        %% Callbacks
        function RecordButtonPushed(app, ~)
            if isempty(app.Instrument) || ~isvalid(app.Instrument)
                return
            end

            if app.Instrument.recording

                % Currently recording -> stop
                abortRecording(app.Instrument);
                updateStatus(app);
                return
            end

            % Apply the record time (software-only) and start
            try
                app.Instrument.record_time = app.RecordTimeField.Value;
                startRecording(app.Instrument);
            catch ME
                uialert(app.Figure, ME.message, ...
                    'Cannot start recording', 'Icon', 'error');
            end
            updateStatus(app);
        end

        function SamplingRateChanged(app, ~)
            applyDeviceField(app, app.SamplingRateField, 'demod_rate');
        end

        function DemodFreqChanged(app, ~)
            applyDeviceField(app, app.DemodFreqField, 'meas_osc_freq');
        end

        function BandwidthChanged(app, ~)
            applyDeviceField(app, app.BandwidthField, 'lowpass_bw');
        end

        function FigureCloseRequest(app, ~)
            try
                if ~isempty(app.Instrument) && isvalid(app.Instrument) ...
                        && app.Instrument.recording
                    abortRecording(app.Instrument);
                end
            catch
            end
            delete(app);
        end

        %% Display updates
        function updatePlots(app)
            if isempty(app.Instrument) || ~isvalid(app.Instrument)
                return
            end

            % getDisplayData decimates from the instrument's buffer directly,
            % so we never copy the full (up to millions of points) record.
            [t, x, y] = getDisplayData(app.Instrument, app.max_display_pts);

            if ~isempty(t)
                set(app.LnXt, 'XData', t, 'YData', x);
                set(app.LnYt, 'XData', t, 'YData', y);
                set(app.LnPs, 'XData', x, 'YData', y);
            end

            updateStatus(app);
            drawnow limitrate
        end

        % Update the lamp, status text, Record button and field-enable
        % state according to whether a recording is under way.
        function updateStatus(app)
            if isempty(app.Instrument) || ~isvalid(app.Instrument)
                return
            end

            rec = app.Instrument.recording;

            % Settings are editable only when idle
            if rec
                en = 'off';
            else
                en = 'on';
            end
            app.RecordTimeField.Enable   = en;
            app.SamplingRateField.Enable = en;
            app.DemodFreqField.Enable    = en;
            app.BandwidthField.Enable    = en;

            if rec
                app.RecordButton.Text   = 'Stop';
                app.StatusLamp.Color     = [0.17 0.65 0.30];   % green
                app.StatusLabel.FontColor = [0.17 0.51 0.34];
                app.StatusLabel.Text = sprintf('Recording: %.2f / %.2f s', ...
                    app.Instrument.elapsed_t, app.Instrument.record_time);
            else
                app.RecordButton.Text = 'Record';
                if isempty(app.Instrument.data_t)
                    app.StatusLamp.Color      = [0.5 0.5 0.5];  % grey
                    app.StatusLabel.FontColor = [0.4 0.4 0.4];
                    app.StatusLabel.Text = 'Idle';
                else
                    mx = mean(app.Instrument.data_x);
                    my = mean(app.Instrument.data_y);
                    set(app.MeanPt, 'XData', mx, 'YData', my);
                    app.StatusLamp.Color      = [0.20 0.50 0.85]; % blue
                    app.StatusLabel.FontColor = [0.15 0.35 0.60];
                    app.StatusLabel.Text = { ...
                        sprintf('Done: %.3f s, %i pts', ...
                            app.Instrument.elapsed_t, ...
                            numel(app.Instrument.data_t)), ...
                        sprintf('mean(X)=%.4g V, mean(Y)=%.4g V', mx, my)};
                end
            end
        end

        function onRecordingStarted(app)
            set(app.MeanPt, 'XData', NaN, 'YData', NaN);
            updateStatus(app);
        end

        function onRecordingFinished(app)
            updatePlots(app);
            refreshFields(app);
            updateStatus(app);
        end
    end

    methods (Access = public)

        function app = GuiZiBrownian(Instrument)
            createComponents(app);
            registerApp(app, app.Figure);

            if nargin >= 1 && ~isempty(Instrument)
                app.Instrument = Instrument;

                app.Listeners{end+1} = addlistener(Instrument, ...
                    'NewDemodSample', @(~,~)updatePlots(app));
                app.Listeners{end+1} = addlistener(Instrument, ...
                    'RecordingStarted', @(~,~)onRecordingStarted(app));
                app.Listeners{end+1} = addlistener(Instrument, ...
                    'RecordingFinished', @(~,~)onRecordingFinished(app));
                app.Listeners{end+1} = addlistener(Instrument, ...
                    'ObjectBeingDestroyed', @(~,~)delete(app));

                refreshFields(app);
                updateStatus(app);
            end

            if nargout == 0
                clear app
            end
        end

        function delete(app)
            for i = 1:numel(app.Listeners)
                try
                    delete(app.Listeners{i});
                catch
                end
            end
            delete(app.Figure);
        end
    end
end
