% GUI for the R&S MXO4 oscilloscope (MyMXO4Scope). Modeled on GuiTekScope.
% Written as a programmatic App (matlab.apps.AppBase) so it runs
% identically to a .mlapp via feval(gui_name, instr).

classdef GuiMXO4Scope < matlab.apps.AppBase

    % Properties that correspond to app components
    properties (Access = public)
        MXO4UIFigure                  matlab.ui.Figure
        CapturetraceButton            matlab.ui.control.Button
        RefreshpanelButton            matlab.ui.control.Button
        AcquisitionButtonGroup        matlab.ui.container.ButtonGroup
        StopButton                    matlab.ui.control.RadioButton
        SingleButton                  matlab.ui.control.RadioButton
        ContinuousButton              matlab.ui.control.RadioButton
        ChannelconfigurationPanel     matlab.ui.container.Panel
        ScaleVDivLabel                matlab.ui.control.Label
        ScaleCH                       matlab.ui.control.NumericEditField
        VScalePlusButton              matlab.ui.control.Button
        VScaleMinusButton             matlab.ui.control.Button
        ChannelDropDownLabel          matlab.ui.control.Label
        ChannelDropDown               matlab.ui.control.DropDown
        CouplingDropDownLabel         matlab.ui.control.Label
        CouplingCH                    matlab.ui.control.DropDown
        OffsetEditFieldLabel          matlab.ui.control.Label
        OffsetCH                      matlab.ui.control.NumericEditField
        TriggerPanel                  matlab.ui.container.Panel
        ModeDropDownLabel             matlab.ui.control.Label
        ModeDropDown                  matlab.ui.control.DropDown
        SourceDropDownLabel           matlab.ui.control.Label
        SourceDropDown                matlab.ui.control.DropDown
        SlopeDropDownLabel            matlab.ui.control.Label
        SlopeDropDown                 matlab.ui.control.DropDown
        LevelVEditFieldLabel          matlab.ui.control.Label
        LevelVEditField               matlab.ui.control.NumericEditField
        TimescalesDivEditFieldLabel   matlab.ui.control.Label
        TimescalesDivEditField        matlab.ui.control.NumericEditField
        NumberofpointsEditFieldLabel  matlab.ui.control.Label
        NumberofpointsEditField       matlab.ui.control.NumericEditField
        DownsampleEditFieldLabel      matlab.ui.control.Label
        DownsampleEditField           matlab.ui.control.NumericEditField
        SampleRateEditFieldLabel      matlab.ui.control.Label
        SampleRateEditField           matlab.ui.control.NumericEditField
        TraceAxes                     matlab.ui.control.UIAxes
        TimeScalePlusButton           matlab.ui.control.Button
        TimeScaleMinusButton          matlab.ui.control.Button
        EnabledchannelsPanel          matlab.ui.container.Panel
        CH4Button                     matlab.ui.control.StateButton
        CH3Button                     matlab.ui.control.StateButton
        CH2Button                     matlab.ui.control.StateButton
        CH1Button                     matlab.ui.control.StateButton
    end

    properties (GetAccess = public, SetAccess = protected)
        GuiSync
        Instr
    end

    methods (Access = public)

        % Plot trace
        function updatePlot(app)
            if ~isempty(app.Instr.Trace.x) && ~isempty(app.Instr.Trace.y)
                plot(app.Instr.Trace, app.TraceAxes);
                app.TraceAxes.XLabel.String = app.Instr.Trace.label_x;
                app.TraceAxes.YLabel.String = app.Instr.Trace.label_y;
            end
        end
    end

    methods (Access = private)

        % Re-link the channel property control elements to the new channel
        function updateChannelTags(app, n_ch)
            reLink(app.GuiSync, app.CouplingCH, sprintf('Instr.cpl%i', n_ch));
            reLink(app.GuiSync, app.OffsetCH,   sprintf('Instr.offset%i', n_ch));
            reLink(app.GuiSync, app.ScaleCH,    sprintf('Instr.scale%i', n_ch));
        end

        % Re-link the trigger level field to the channel of the trigger
        % source. R&S scopes keep a separate level per source. For non
        % channel sources (external, line) the level field is disabled.
        function updateTrigLevel(app)
            src = app.SourceDropDown.Value;
            tok = regexp(lower(src), '^ch?(\d+)$', 'tokens');

            if ~isempty(tok) && str2double(tok{1}{1}) <= app.Instr.channel_no
                n = str2double(tok{1}{1});
                app.LevelVEditField.Enable = 'on';
                reLink(app.GuiSync, app.LevelVEditField, ...
                    sprintf('Instr.trig_lev%i', n));
            else
                app.LevelVEditField.Enable = 'off';
            end
        end

        % Map the coupling value the scope reports (which may be a short
        % form such as 'DCL') to one of the dropdown items. 'DC' is a
        % prefix of 'DCLimit', so the check order matters.
        function val = normalizeCoupling(~, raw)
            raw = upper(strtrim(char(raw)));
            if startsWith(raw, 'DCL')
                val = 'DCLimit';
            elseif startsWith(raw, 'AC')
                val = 'AC';
            elseif startsWith(raw, 'DC')
                val = 'DC';
            else
                val = 'DCLimit';
            end
        end

        function createLinks(app)
            addLink(app.GuiSync, app.ChannelDropDown,          'Instr.channel');
            addLink(app.GuiSync, app.NumberofpointsEditField,  'Instr.point_no');
            addLink(app.GuiSync, app.SampleRateEditField,      'Instr.sample_rate');
            addLink(app.GuiSync, app.DownsampleEditField,      'Instr.downsample');
            addLink(app.GuiSync, app.TimescalesDivEditField,   'Instr.time_scale');

            % Trigger panel
            addLink(app.GuiSync, app.SourceDropDown, 'Instr.trig_source');
            addLink(app.GuiSync, app.ModeDropDown,   'Instr.trig_mode');
            addLink(app.GuiSync, app.SlopeDropDown,  'Instr.trig_slope');

            % Channel-specific elements are initialized with dummy tags and
            % then re-linked according to the channel selection. The
            % coupling dropdown normalizes the scope's short-form reply
            % (e.g. 'DCL') to the displayed item (e.g. 'DCLimit').
            addLink(app.GuiSync, app.CouplingCH, 'Instr.cpl1', ...
                'outputProcessingFcn', @(x)app.normalizeCoupling(x));
            addLink(app.GuiSync, app.ScaleCH,         'Instr.scale1');
            addLink(app.GuiSync, app.OffsetCH,        'Instr.offset1');
            addLink(app.GuiSync, app.LevelVEditField, 'Instr.trig_lev1');

            updateChannelTags(app, app.Instr.channel);
            updateTrigLevel(app);

            for i = 1:4
                b_tag = sprintf('CH%iButton', i);
                if i <= app.Instr.channel_no
                    addLink(app.GuiSync, app.(b_tag), ...
                        sprintf('Instr.enable%i', i));
                else
                    app.(b_tag).Visible = 'off';
                    app.(b_tag).Enable = 'off';
                end
            end
        end
    end

    % Callbacks that handle component events
    methods (Access = private)

        % Code that executes after component creation
        function startupFcn(app, Instrument)
            app.Instr = Instrument;
            app.GuiSync = MyGuiSync(app, 'KernelObj', Instrument);

            L = addlistener(app.Instr, 'NewData', @(~,~)updatePlot(app));
            addToCleanup(app.GuiSync, L);

            % Initialize the channel selector
            try
                app.ChannelDropDown.Items = arrayfun( ...
                    @(x)sprintf('%i', x), 1:app.Instr.channel_no, ...
                    'UniformOutput', false);
                app.ChannelDropDown.ItemsData = 1:app.Instr.channel_no;

                b_tag = sprintf('CH%iButton', app.Instr.channel);
                app.(b_tag).Enable = 'off';
            catch ME
                warning(ME.message)
            end

            % Coupling options are set manually (the cpl commands carry no
            % value list, see createLinks / normalizeCoupling).
            app.CouplingCH.Items = {'DC', 'DCLimit', 'AC'};
            app.CouplingCH.ItemsData = {'DC', 'DCLimit', 'AC'};

            createLinks(app);
        end

        % Button pushed function: CapturetraceButton
        function CapturetraceButtonPushed(app, event)
            readTrace(app.Instr);
        end

        % Button pushed function: RefreshpanelButton
        function RefreshpanelButtonPushed(app, event)
            sync(app.Instr);
        end

        % Selection changed function: AcquisitionButtonGroup
        function AcquisitionButtonGroupSelectionChanged(app, event)
            selectedButton = app.AcquisitionButtonGroup.SelectedObject;
            switch selectedButton.Text
                case 'Stop'
                    stopAcquisition(app.Instr);
                case 'Single'
                    acquireSingle(app.Instr);
                    app.StopButton.Value = true;
                case 'Continuous'
                    acquireContinuous(app.Instr);
                otherwise
                    error('Trigger case unknown in callback');
            end
        end

        % Button pushed function: TimeScalePlusButton
        function TimeScalePlusButtonPushed(app, event)
            app.Instr.time_scale = app.Instr.time_scale*2;
            sync(app.Instr);
        end

        % Button pushed function: TimeScaleMinusButton
        function TimeScaleMinusButtonPushed(app, event)
            app.Instr.time_scale = app.Instr.time_scale/2;
            sync(app.Instr);
        end

        % Value changed function: ChannelDropDown
        function ChannelDropDownValueChanged(app, event)
            n_ch = app.ChannelDropDown.Value;

            % Re-link the channel property control elements
            updateChannelTags(app, n_ch);
            for i = 1:4
                b_tag = sprintf('CH%iButton', i);
                if i == n_ch
                    app.(b_tag).Enable = 'off';
                else
                    app.(b_tag).Enable = 'on';
                end
            end
            enable_cmd = sprintf('enable%i', n_ch);

            app.Instr.(enable_cmd) = true;
            app.Instr.channel = n_ch;
        end

        % Value changed function: SourceDropDown
        % A manual callback is used (to relink the level field), so the
        % write to the instrument that addLink would normally create must
        % be performed explicitly here.
        function SourceDropDownValueChanged(app, event)
            app.Instr.trig_source = app.SourceDropDown.Value;
            updateTrigLevel(app);
        end

        % Button pushed function: VScalePlusButton
        function VScalePlusButtonPushed(app, event)
            n_ch = app.ChannelDropDown.Value;
            tag = sprintf('scale%i', n_ch);
            app.Instr.(tag) = app.Instr.(tag)*2;
            sync(app.Instr);
        end

        % Button pushed function: VScaleMinusButton
        function VScaleMinusButtonPushed(app, event)
            n_ch = app.ChannelDropDown.Value;
            tag = sprintf('scale%i', n_ch);
            app.Instr.(tag) = app.Instr.(tag)/2;
            sync(app.Instr);
        end
    end

    % Component initialization
    methods (Access = private)

        % Create UIFigure and components
        function createComponents(app)

            % Create MXO4UIFigure and hide until all components created
            app.MXO4UIFigure = uifigure('Visible', 'off');
            app.MXO4UIFigure.Position = [100 100 821 421];
            app.MXO4UIFigure.Name = 'R&S MXO4';
            app.MXO4UIFigure.Resize = 'off';

            % Create CapturetraceButton
            app.CapturetraceButton = uibutton(app.MXO4UIFigure, 'push');
            app.CapturetraceButton.ButtonPushedFcn = createCallbackFcn(app, @CapturetraceButtonPushed, true);
            app.CapturetraceButton.Position = [24 97 130 22];
            app.CapturetraceButton.Text = 'Capture trace';

            % Create RefreshpanelButton
            app.RefreshpanelButton = uibutton(app.MXO4UIFigure, 'push');
            app.RefreshpanelButton.ButtonPushedFcn = createCallbackFcn(app, @RefreshpanelButtonPushed, true);
            app.RefreshpanelButton.Position = [703 12 100 22];
            app.RefreshpanelButton.Text = 'Refresh panel';

            % Create AcquisitionButtonGroup
            app.AcquisitionButtonGroup = uibuttongroup(app.MXO4UIFigure);
            app.AcquisitionButtonGroup.SelectionChangedFcn = createCallbackFcn(app, @AcquisitionButtonGroupSelectionChanged, true);
            app.AcquisitionButtonGroup.Title = 'Acquisition';
            app.AcquisitionButtonGroup.Position = [544 308 100 106];

            % Create StopButton
            app.StopButton = uiradiobutton(app.AcquisitionButtonGroup);
            app.StopButton.Text = 'Stop';
            app.StopButton.Position = [11 60 47 15];
            app.StopButton.Value = true;

            % Create SingleButton
            app.SingleButton = uiradiobutton(app.AcquisitionButtonGroup);
            app.SingleButton.Text = 'Single';
            app.SingleButton.Position = [11 38 57 15];

            % Create ContinuousButton
            app.ContinuousButton = uiradiobutton(app.AcquisitionButtonGroup);
            app.ContinuousButton.Text = 'Continuous';
            app.ContinuousButton.Position = [11 16 85 15];

            % Create ChannelconfigurationPanel
            app.ChannelconfigurationPanel = uipanel(app.MXO4UIFigure);
            app.ChannelconfigurationPanel.Title = 'Channel configuration';
            app.ChannelconfigurationPanel.Position = [243 10 445 109];

            % Create ScaleVDivLabel
            app.ScaleVDivLabel = uilabel(app.ChannelconfigurationPanel);
            app.ScaleVDivLabel.VerticalAlignment = 'top';
            app.ScaleVDivLabel.Position = [126 66 76 15];
            app.ScaleVDivLabel.Text = 'Scale (V/Div)';

            % Create ScaleCH
            app.ScaleCH = uieditfield(app.ChannelconfigurationPanel, 'numeric');
            app.ScaleCH.ValueDisplayFormat = '%.4g';
            app.ScaleCH.Position = [124 36 74 22];

            % Create VScalePlusButton
            app.VScalePlusButton = uibutton(app.ChannelconfigurationPanel, 'push');
            app.VScalePlusButton.ButtonPushedFcn = createCallbackFcn(app, @VScalePlusButtonPushed, true);
            app.VScalePlusButton.FontWeight = 'bold';
            app.VScalePlusButton.Position = [161 12 37 22];
            app.VScalePlusButton.Text = '+';

            % Create VScaleMinusButton
            app.VScaleMinusButton = uibutton(app.ChannelconfigurationPanel, 'push');
            app.VScaleMinusButton.ButtonPushedFcn = createCallbackFcn(app, @VScaleMinusButtonPushed, true);
            app.VScaleMinusButton.FontWeight = 'bold';
            app.VScaleMinusButton.Position = [124 12 36 22];
            app.VScaleMinusButton.Text = '–';

            % Create ChannelDropDownLabel
            app.ChannelDropDownLabel = uilabel(app.ChannelconfigurationPanel);
            app.ChannelDropDownLabel.HorizontalAlignment = 'right';
            app.ChannelDropDownLabel.VerticalAlignment = 'top';
            app.ChannelDropDownLabel.Position = [4 40 52 15];
            app.ChannelDropDownLabel.Text = 'Channel';

            % Create ChannelDropDown
            app.ChannelDropDown = uidropdown(app.ChannelconfigurationPanel);
            app.ChannelDropDown.Items = {'1', '2', '3', '4'};
            app.ChannelDropDown.ValueChangedFcn = createCallbackFcn(app, @ChannelDropDownValueChanged, true);
            app.ChannelDropDown.Position = [64 36 40 22];
            app.ChannelDropDown.Value = '1';

            % Create CouplingDropDownLabel
            app.CouplingDropDownLabel = uilabel(app.ChannelconfigurationPanel);
            app.CouplingDropDownLabel.HorizontalAlignment = 'center';
            app.CouplingDropDownLabel.VerticalAlignment = 'top';
            app.CouplingDropDownLabel.Position = [218 66 55 15];
            app.CouplingDropDownLabel.Text = 'Coupling';

            % Create CouplingCH
            app.CouplingCH = uidropdown(app.ChannelconfigurationPanel);
            app.CouplingCH.Items = {};
            app.CouplingCH.Position = [219 36 53 22];
            app.CouplingCH.Value = {};

            % Create OffsetEditFieldLabel
            app.OffsetEditFieldLabel = uilabel(app.ChannelconfigurationPanel);
            app.OffsetEditFieldLabel.HorizontalAlignment = 'center';
            app.OffsetEditFieldLabel.VerticalAlignment = 'top';
            app.OffsetEditFieldLabel.Position = [290 66 56 15];
            app.OffsetEditFieldLabel.Text = 'Offset';

            % Create OffsetCH
            app.OffsetCH = uieditfield(app.ChannelconfigurationPanel, 'numeric');
            app.OffsetCH.Position = [291 36 55 22];

            % Create TriggerPanel
            app.TriggerPanel = uipanel(app.MXO4UIFigure);
            app.TriggerPanel.Title = 'Trigger';
            app.TriggerPanel.Position = [658 250 156 164];

            % Create ModeDropDownLabel
            app.ModeDropDownLabel = uilabel(app.TriggerPanel);
            app.ModeDropDownLabel.HorizontalAlignment = 'right';
            app.ModeDropDownLabel.VerticalAlignment = 'top';
            app.ModeDropDownLabel.Position = [18 116 36 15];
            app.ModeDropDownLabel.Text = 'Mode';

            % Create ModeDropDown
            app.ModeDropDown = uidropdown(app.TriggerPanel);
            app.ModeDropDown.Items = {};
            app.ModeDropDown.Position = [69 112 73 22];
            app.ModeDropDown.Value = {};

            % Create SourceDropDownLabel
            app.SourceDropDownLabel = uilabel(app.TriggerPanel);
            app.SourceDropDownLabel.HorizontalAlignment = 'right';
            app.SourceDropDownLabel.VerticalAlignment = 'top';
            app.SourceDropDownLabel.Position = [10 84 44 15];
            app.SourceDropDownLabel.Text = 'Source';

            % Create SourceDropDown
            app.SourceDropDown = uidropdown(app.TriggerPanel);
            app.SourceDropDown.Items = {};
            app.SourceDropDown.ValueChangedFcn = createCallbackFcn(app, @SourceDropDownValueChanged, true);
            app.SourceDropDown.Position = [69 79 73 22];
            app.SourceDropDown.Value = {};

            % Create SlopeDropDownLabel
            app.SlopeDropDownLabel = uilabel(app.TriggerPanel);
            app.SlopeDropDownLabel.HorizontalAlignment = 'right';
            app.SlopeDropDownLabel.VerticalAlignment = 'top';
            app.SlopeDropDownLabel.Position = [20 50 34 15];
            app.SlopeDropDownLabel.Text = 'Slope';

            % Create SlopeDropDown
            app.SlopeDropDown = uidropdown(app.TriggerPanel);
            app.SlopeDropDown.Items = {};
            app.SlopeDropDown.Position = [69 46 73 22];
            app.SlopeDropDown.Value = {};

            % Create LevelVEditFieldLabel
            app.LevelVEditFieldLabel = uilabel(app.TriggerPanel);
            app.LevelVEditFieldLabel.HorizontalAlignment = 'right';
            app.LevelVEditFieldLabel.VerticalAlignment = 'top';
            app.LevelVEditFieldLabel.Position = [5 17 52 15];
            app.LevelVEditFieldLabel.Text = 'Level [V]';

            % Create LevelVEditField
            app.LevelVEditField = uieditfield(app.TriggerPanel, 'numeric');
            app.LevelVEditField.Position = [71 13 71 22];

            % Create TimescalesDivEditFieldLabel
            app.TimescalesDivEditFieldLabel = uilabel(app.MXO4UIFigure);
            app.TimescalesDivEditFieldLabel.HorizontalAlignment = 'right';
            app.TimescalesDivEditFieldLabel.VerticalAlignment = 'top';
            app.TimescalesDivEditFieldLabel.Position = [586 150 100 15];
            app.TimescalesDivEditFieldLabel.Text = 'Time scale [s/Div]';

            % Create TimescalesDivEditField
            app.TimescalesDivEditField = uieditfield(app.MXO4UIFigure, 'numeric');
            app.TimescalesDivEditField.ValueDisplayFormat = '%.4g';
            app.TimescalesDivEditField.Position = [701 146 100 22];

            % Create NumberofpointsEditFieldLabel
            app.NumberofpointsEditFieldLabel = uilabel(app.MXO4UIFigure);
            app.NumberofpointsEditFieldLabel.HorizontalAlignment = 'right';
            app.NumberofpointsEditFieldLabel.VerticalAlignment = 'top';
            app.NumberofpointsEditFieldLabel.Position = [586 185 98 15];
            app.NumberofpointsEditFieldLabel.Text = 'Number of points';

            % Create NumberofpointsEditField
            app.NumberofpointsEditField = uieditfield(app.MXO4UIFigure, 'numeric');
            app.NumberofpointsEditField.ValueDisplayFormat = '%.0f';
            app.NumberofpointsEditField.Position = [701 181 100 22];

            % Create DownsampleEditFieldLabel
            app.DownsampleEditFieldLabel = uilabel(app.MXO4UIFigure);
            app.DownsampleEditFieldLabel.HorizontalAlignment = 'right';
            app.DownsampleEditFieldLabel.VerticalAlignment = 'top';
            app.DownsampleEditFieldLabel.Position = [586 220 98 15];
            app.DownsampleEditFieldLabel.Text = 'Downsample';

            % Create DownsampleEditField
            app.DownsampleEditField = uieditfield(app.MXO4UIFigure, 'numeric');
            app.DownsampleEditField.Limits = [1 Inf];
            app.DownsampleEditField.RoundFractionalValues = 'on';
            app.DownsampleEditField.ValueDisplayFormat = '%.0f';
            app.DownsampleEditField.Position = [701 216 100 22];
            app.DownsampleEditField.Value = 1;

            % Create TraceAxes
            app.TraceAxes = uiaxes(app.MXO4UIFigure);
            xlabel(app.TraceAxes, 'Time')
            ylabel(app.TraceAxes, 'Voltage')
            app.TraceAxes.Box = 'on';
            app.TraceAxes.XGrid = 'on';
            app.TraceAxes.YGrid = 'on';
            app.TraceAxes.Position = [1 139 531 283];

            % Create TimeScalePlusButton
            app.TimeScalePlusButton = uibutton(app.MXO4UIFigure, 'push');
            app.TimeScalePlusButton.ButtonPushedFcn = createCallbackFcn(app, @TimeScalePlusButtonPushed, true);
            app.TimeScalePlusButton.FontWeight = 'bold';
            app.TimeScalePlusButton.Position = [752 120 49 22];
            app.TimeScalePlusButton.Text = '+';

            % Create TimeScaleMinusButton
            app.TimeScaleMinusButton = uibutton(app.MXO4UIFigure, 'push');
            app.TimeScaleMinusButton.ButtonPushedFcn = createCallbackFcn(app, @TimeScaleMinusButtonPushed, true);
            app.TimeScaleMinusButton.FontWeight = 'bold';
            app.TimeScaleMinusButton.Position = [702 120 49 22];
            app.TimeScaleMinusButton.Text = '–';

            % Create SampleRateEditFieldLabel
            app.SampleRateEditFieldLabel = uilabel(app.MXO4UIFigure);
            app.SampleRateEditFieldLabel.HorizontalAlignment = 'center';
            app.SampleRateEditFieldLabel.Position = [700 96 100 15];
            app.SampleRateEditFieldLabel.Text = 'Sample rate (Sa/s)';

            % Create SampleRateEditField
            app.SampleRateEditField = uieditfield(app.MXO4UIFigure, 'numeric');
            app.SampleRateEditField.ValueDisplayFormat = '%.4g';
            app.SampleRateEditField.Position = [700 74 100 22];

            % Create EnabledchannelsPanel
            app.EnabledchannelsPanel = uipanel(app.MXO4UIFigure);
            app.EnabledchannelsPanel.Title = 'Enabled channels';
            app.EnabledchannelsPanel.Position = [24 11 208 45];

            % Create CH4Button
            app.CH4Button = uibutton(app.EnabledchannelsPanel, 'state');
            app.CH4Button.Text = 'CH4';
            app.CH4Button.FontSize = 10;
            app.CH4Button.Position = [157 2 46 20];

            % Create CH3Button
            app.CH3Button = uibutton(app.EnabledchannelsPanel, 'state');
            app.CH3Button.Text = 'CH3';
            app.CH3Button.FontSize = 10;
            app.CH3Button.Position = [106 2 46 20];

            % Create CH2Button
            app.CH2Button = uibutton(app.EnabledchannelsPanel, 'state');
            app.CH2Button.Text = 'CH2';
            app.CH2Button.FontSize = 10;
            app.CH2Button.Position = [55 2 46 20];

            % Create CH1Button
            app.CH1Button = uibutton(app.EnabledchannelsPanel, 'state');
            app.CH1Button.Text = 'CH1';
            app.CH1Button.FontSize = 10;
            app.CH1Button.Position = [4 2 46 20];

            % Show the figure after all components are created
            app.MXO4UIFigure.Visible = 'on';
        end
    end

    % App creation and deletion
    methods (Access = public)

        % Construct app
        function app = GuiMXO4Scope(varargin)

            % Create UIFigure and components
            createComponents(app)

            % Register the app with App Designer
            registerApp(app, app.MXO4UIFigure)

            % Execute the startup function
            runStartupFcn(app, @(app)startupFcn(app, varargin{:}))

            if nargout == 0
                clear app
            end
        end

        % Code that executes before app deletion
        function delete(app)

            % Delete UIFigure when app is deleted
            delete(app.MXO4UIFigure)
        end
    end
end
