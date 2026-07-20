% Class for recording the Brownian (thermal) motion of a mechanical
% oscillator using a Zurich Instruments UHF or MF lock-in amplifier.
%
% Operation: the demodulator is subscribed and polled continuously; the
% in-phase (x) and quadrature (y) components are recorded for a
% user-defined record_time. No drive, trigger, averaging or gating is
% applied - the resonator evolves freely and only the demodulated
% interferometer signal is captured. On completion three traces are
% produced and dispatched as a NewData event (picked up by MyDaq):
%
%     X(t)   - in-phase quadrature vs time      (mean stored in metadata)
%     Y(t)   - quadrature vs time               (mean stored in metadata)
%     X(Y)   - phase-space path (parametric, x vs y)
%
% This is deliberately a stripped-down sibling of MyZiRingdown: it reuses
% the lock-in session and demodulator handling but omits all driving,
% triggering, adaptive-oscillator, aux-out gating and Moku:Go interaction.
%
% Note on concurrency: the ZI LabOne MEX keeps a single process-wide
% session, so ziDAQ('poll', ...) drains the demodulator buffer for every
% subscription. Do not run a MyZiRingdown acquisition (its poll timer) at
% the same time as a Brownian recording - the two would steal each other's
% samples. Running alongside the Moku:Go PID lock is fine (separate
% hardware); the interferometer stays locked throughout.

classdef MyZiBrownian < MyZiLockIn & MyDataSource & MyGuiCont

    properties (Access = public, SetObservable = true)

        % Duration of the recorded quadrature time series
        record_time = 10 % (s)
    end

    % Properties which are read or set only once during initialization
    properties (GetAccess = public, SetAccess = {?MyClassParser}, ...
            SetObservable = true)

        % Enumeration for demodulators and oscillators starts from 1
        demod = 1 % demodulator used for the measurement

        % Node path of the measurement demodulator. Enumeration in the
        % node structure starts from 0, so demod #1 is '/dev.../demods/0'.
        demod_path = '/dev4090/demods/0'

        % Oscillator used to demodulate. Its frequency (meas_osc_freq) is
        % typically set to a mechanical mode identified from the spectrum.
        meas_osc = 1

        % Signal input, integers above 1 correspond to main inputs, aux
        % input etc. (see the user interface for device-specific details)
        signal_in = 1

        % Poll duration of 1 ms practically means that ziDAQ('poll', ...
        % returns immediately with the data accumulated since the previous
        % function call.
        poll_duration = 0.001 % s
        poll_timeout = 50 % ms
    end

    % Internal variables
    properties (GetAccess = public, SetAccess = protected, SetObservable)

        recording = false % true while a recording is under way

        % Reference timestamp at the beginning of the record (uint64)
        t0

        elapsed_t = 0 % Time elapsed since the recording was started (s)

        % Number of valid samples currently stored in the buffers
        n_samples = 0
    end

    % Full-resolution recorded quadratures, exposed as the valid portion of
    % the preallocated buffers. Preallocation keeps the poll callback O(1) per
    % sample, so long fast records do not slow down and start dropping polls.
    properties (Dependent = true)
        data_t % (s)
        data_x % (V), in-phase quadrature
        data_y % (V), quadrature
        poll_period % (s)
    end

    % Private buffers and timer
    properties (Access = private)
        PollTimer
        buf_t   % preallocated time buffer (s)
        buf_x   % preallocated in-phase buffer (V)
        buf_y   % preallocated quadrature buffer (V)
        capacity = 0
    end

    events
        NewDemodSample      % New demodulator samples received (live GUI)
        RecordingStarted    % A new recording has been started
        RecordingFinished   % A recording has completed
    end

    methods (Access = public)

        %% Constructor and destructor
        function this = MyZiBrownian(varargin)
            P = MyClassParser(this);
            addParameter(P, 'poll_period', 0.1, @isnumeric);
            processInputs(P, this, varargin{:});

            % Trace is inherited from MyDataSource; the output traces are
            % created explicitly at the end of a recording, so the default
            % is only a placeholder here.
            this.Trace = MyTrace(...
                'name_x','Time',...
                'unit_x','s',...
                'name_y','Quadrature',...
                'unit_y','V');

            % Poll timer for asynchronous data readout, identical in spirit
            % to MyZiRingdown. Fixed spacing is the most robust mode when
            % the exact interval between callbacks is not critical, and the
            % 'drop' busy mode avoids piling up callbacks - the data is held
            % in the ZI data-server buffer since the previous poll.
            this.PollTimer = timer(...
                'BusyMode',         'drop',...
                'ExecutionMode',    'fixedSpacing',...
                'Period',           P.Results.poll_period,...
                'TimerFcn',         @this.pollTimerCallback);

            createApiSession(this);

            % After the session is created and dev_id is known, build the
            % demodulator path.
            this.demod_path = sprintf('/%s/demods/%i', this.dev_id, ...
                this.demod-1);

            createCommandList(this);
        end

        function delete(this)

            % The delete function should never throw, so protect statements
            try
                stopPoll(this)
            catch ME
                warning(['Could not unsubscribe from the demodulator ', ...
                    'or stop the poll timer. Error: ' ME.message])
            end

            % Delete the timer to prevent it from running indefinitely in
            % the case of a program crash
            try
                delete(this.PollTimer)
            catch ME
                warning(['Could not delete the poll timer. ' ME.message])
            end
        end

        %% Recording control

        % Start recording the quadratures for record_time seconds. The
        % function returns immediately; acquisition proceeds on the timer
        % and completes asynchronously, firing NewData when done.
        function startRecording(this)
            if this.recording

                % Ignore repeated calls while already recording
                disp('MyZiBrownian is already recording.')
                return
            end

            % Fail early and clearly if no device session was established
            % (e.g. wrong serial), instead of letting a command readFcn
            % throw a cryptic 'Server not connected' error inside sync().
            assert(~isempty(this.dev_id), 'MyZiBrownian:notConnected', ...
                ['No lock-in session: device ''%s'' was not found. ' ...
                'Check the serial and that it is visible in the LabOne ' ...
                'user interface, then recreate the instrument.'], ...
                this.dev_serial);

            sync(this);

            % Update the demodulator path in case demod was changed
            this.demod_path = sprintf('/%s/demods/%i', ...
                this.dev_id, this.demod-1);

            % Configure the demodulator routing deterministically. The
            % demodulation bandwidth (lowpass_bw) and transfer rate
            % (demod_rate) are taken from the current MFLI configuration,
            % so set them in LabOne or via the properties beforehand.
            ziDAQ('setInt', ...
                [this.demod_path,'/adcselect'], this.signal_in-1);
            ziDAQ('setInt', ...
                [this.demod_path,'/oscselect'], this.meas_osc-1);
            ziDAQ('setInt', [this.demod_path,'/enable'], 1);

            % Preallocate the data buffers to the expected length (record_time
            % at the current transfer rate, plus margin). Filling by index in
            % the poll callback is O(1) per sample; growing by concatenation
            % would be O(N^2) and eventually overrun the poll period on long
            % records, making the 'drop' timer discard polls (i.e. data gaps).
            cap = max(1024, ceil(this.record_time * this.demod_rate * 1.2));
            this.buf_t = zeros(cap, 1);
            this.buf_x = zeros(cap, 1);
            this.buf_y = zeros(cap, 1);
            this.capacity = cap;
            this.n_samples = 0;
            this.elapsed_t = 0;
            this.t0 = [];

            % Subscribe to continuously receive demodulator samples
            ziDAQ('subscribe', [this.demod_path,'/sample']);

            % Discard any samples accumulated before subscription so the
            % record starts cleanly
            ziDAQ('poll', this.poll_duration, this.poll_timeout);

            this.recording = true;
            notify(this, 'RecordingStarted');

            start(this.PollTimer)
        end

        % Stop an ongoing recording without producing output traces.
        % Used e.g. when the GUI is closed mid-recording.
        function abortRecording(this)
            stopPoll(this)
            this.recording = false;
            this.elapsed_t = 0;
        end

        function stopPoll(this)
            stop(this.PollTimer)
            try
                ziDAQ('unsubscribe', [this.demod_path,'/sample']);
            catch
            end
        end

        % Return the recorded data decimated to at most max_pts points, for
        % live/finished GUI plotting without copying the whole record.
        function [t, x, y] = getDisplayData(this, max_pts)
            n = this.n_samples;
            if n == 0
                t = []; x = []; y = [];
                return
            end
            step = max(1, floor(n/max_pts));
            idx = 1:step:n;
            t = this.buf_t(idx);
            x = this.buf_x(idx);
            y = this.buf_y(idx);
        end

        % Main function that polls data from the device demodulator
        function pollTimerCallback(this, ~, ~)
            Data = ziDAQ('poll', this.poll_duration, this.poll_timeout);

            try

                % Get the new demodulator data
                DemodSample = Data.(this.dev_id).demods(this.demod).sample;
            catch
                return
            end

            if ~this.recording || isempty(DemodSample.timestamp)
                return
            end

            % On the first samples, store the reference time
            if this.n_samples == 0
                this.t0 = DemodSample.timestamp(1);
            end

            % Subtract the reference time, convert timestamps to seconds
            ts = double(DemodSample.timestamp - this.t0)/this.clockbase;
            xq = DemodSample.x;
            yq = DemodSample.y;

            % Check whether the record is complete and trim the surplus
            rec_finished = (ts(end) >= this.record_time);
            if rec_finished
                ind = (ts < this.record_time);
                ts = ts(ind);
                xq = xq(ind);
                yq = yq(ind);
            end

            % Write the new samples into the preallocated buffers by index,
            % growing them only if the record runs past the expected length
            k = numel(ts);
            if k > 0
                if this.n_samples + k > this.capacity
                    grow = max(this.capacity, this.n_samples + k - this.capacity);
                    this.buf_t = [this.buf_t; zeros(grow, 1)];
                    this.buf_x = [this.buf_x; zeros(grow, 1)];
                    this.buf_y = [this.buf_y; zeros(grow, 1)];
                    this.capacity = this.capacity + grow;
                end
                idx = this.n_samples + (1:k);
                this.buf_t(idx) = ts(:);
                this.buf_x(idx) = xq(:);
                this.buf_y(idx) = yq(:);
                this.n_samples = this.n_samples + k;
                this.elapsed_t = this.buf_t(this.n_samples);
            end

            % Notify listeners (the GUI) that new samples are available
            notify(this, 'NewDemodSample');

            if rec_finished
                finishRecording(this);
            end
        end
    end

    methods (Access = protected)

        % Finalize a completed recording: build the three output traces,
        % attach the per-quadrature means, and dispatch them as NewData.
        function finishRecording(this)
            stopPoll(this)
            this.recording = false;

            mean_x = mean(this.data_x);
            mean_y = mean(this.data_y);

            % X(t): in-phase quadrature vs time
            Tx = MyTrace('x', this.data_t, 'y', this.data_x, ...
                'name_x', 'Time',         'unit_x', 's', ...
                'name_y', 'X quadrature', 'unit_y', 'V');
            Tx.UserMetadata = makeStatMetadata(this, mean_x, 'X');

            % Y(t): quadrature vs time
            Ty = MyTrace('x', this.data_t, 'y', this.data_y, ...
                'name_x', 'Time',         'unit_x', 's', ...
                'name_y', 'Y quadrature', 'unit_y', 'V');
            Ty.UserMetadata = makeStatMetadata(this, mean_y, 'Y');

            % X(Y): phase-space path (parametric in time)
            Txy = MyTrace('x', this.data_x, 'y', this.data_y, ...
                'name_x', 'X quadrature', 'unit_x', 'V', ...
                'name_y', 'Y quadrature', 'unit_y', 'V');

            % Dispatch to the DAQ. The tags become filename/name suffixes.
            triggerNewData(this, ...
                'traces',     {Tx, Ty, Txy}, ...
                'trace_tags', {'_X', '_Y', '_XY'});

            notify(this, 'RecordingFinished');
        end

        % Metadata attached to a single-quadrature trace, storing its mean
        function Mdt = makeStatMetadata(~, mean_val, quad_name)
            Mdt = MyMetadata('title', 'BrownianStatistics');
            addParam(Mdt, 'mean', mean_val, ...
                'comment', sprintf('Mean of the %s quadrature (V)', ...
                quad_name));
        end

        function createCommandList(this)

            % Demodulation (measurement oscillator) frequency
            addCommand(this, 'meas_osc_freq', ...
                'readFcn',  @this.readMeasOscFreq, ...
                'writeFcn', @this.writeMeasOscFreq, ...
                'info',     '(Hz)');

            addCommand(this, 'lowpass_order', ...
                'readFcn',  @this.readLowpassOrder, ...
                'writeFcn', @this.writeLowpassOrder, ...
                'default',  1);

            addCommand(this, 'lowpass_bw', ...
                'readFcn',  @this.readLowpassBw, ...
                'writeFcn', @this.writeLowpassBw, ...
                'info',     '3 dB bandwidth of the lowpass filter (Hz)');

            addCommand(this, 'demod_rate', ...
                'readFcn',  @this.readDemodRate, ...
                'writeFcn', @this.writeDemodRate, ...
                'info',     ['Rate at which demodulator data is ' ...
                    'transferred to the computer (samples/s)']);
        end

        function val = readMeasOscFreq(this)
            path = sprintf('/%s/oscs/%i/freq', this.dev_id, ...
                this.meas_osc-1);
            val = ziDAQ('getDouble', path);
        end

        function writeMeasOscFreq(this, val)
            path = sprintf('/%s/oscs/%i/freq', this.dev_id, ...
                this.meas_osc-1);
            ziDAQ('setDouble', path, val);
        end

        function n = readLowpassOrder(this)
            n = ziDAQ('getInt', [this.demod_path,'/order']);
        end

        function writeLowpassOrder(this, val)
            assert(any(val==[1,2,3,4,5,6,7,8]), ['Low-pass filter ', ...
                'order must be an integer between 1 and 8'])
            ziDAQ('setInt', [this.demod_path,'/order'], val);
        end

        function bw = readLowpassBw(this)
            tc = ziDAQ('getDouble', [this.demod_path,'/timeconstant']);
            bw = ziTC2BW(tc, this.lowpass_order);
        end

        function writeLowpassBw(this, val)
            tc = ziBW2TC(val, this.lowpass_order);
            ziDAQ('setDouble', [this.demod_path,'/timeconstant'], tc);
        end

        function val = readDemodRate(this)
            val = ziDAQ('getDouble', [this.demod_path,'/rate']);
        end

        function writeDemodRate(this, val)
            ziDAQ('setDouble', [this.demod_path,'/rate'], val);
        end

        function createMetadata(this)
            createMetadata@MyZiLockIn(this);

            % Demodulator parameters
            addObjProp(this.Metadata, this, 'demod', 'comment', ...
                'Number of the demodulator in use (starting from 1)');
            addObjProp(this.Metadata, this, 'meas_osc', 'comment', ...
                'Measurement oscillator number');
            addObjProp(this.Metadata, this, 'signal_in', 'comment', ...
                'Signal input number');

            % Software parameters
            addObjProp(this.Metadata, this, 'record_time', ...
                'comment', '(s)');

            % Timer poll parameters
            addParam(this.Metadata, 'poll_period', this.poll_period, ...
                'comment', '(s)');
            addObjProp(this.Metadata, this, 'poll_duration', ...
                'comment', '(s)');
            addObjProp(this.Metadata, this, 'poll_timeout', ...
                'comment', '(ms)');
        end
    end

    %% Set and get methods
    methods
        function set.record_time(this, val)
            assert(isnumeric(val) && isscalar(val) && val>0, ...
                'record_time must be a positive number.')
            this.record_time = val;
        end

        function val = get.data_t(this)
            val = this.buf_t(1:this.n_samples);
        end

        function val = get.data_x(this)
            val = this.buf_x(1:this.n_samples);
        end

        function val = get.data_y(this)
            val = this.buf_y(1:this.n_samples);
        end

        function val = get.poll_period(this)
            val = this.PollTimer.Period;
        end
    end
end
