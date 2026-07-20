% Generic class for controlling Rohde & Schwarz oscilloscopes.
% Common functionality shared by the RTB2000 and MXO4 series. Model
% specific command lists and the waveform data query are implemented in
% subclasses (MyRTB2004Scope, MyMXO4Scope).

classdef MyRohdeScope < MyScpiInstrument & MyDataSource & MyCommCont ...
        & MyGuiCont

    properties (GetAccess = public, ...
            SetAccess = {?MyClassParser, ?MyRohdeScope})

        % Number of channels
        channel_no = 4
    end

    properties (GetAccess = public, SetAccess = public, SetObservable = true)

        % Client-side selection of the channel used for trace readout. R&S
        % scopes name the channel inside the data query rather than with a
        % dedicated "data source" command, so this is a plain property.
        channel = 1

        % Decimation factor applied to the trace after readout, before it
        % is plotted and passed on for saving. 1 keeps every point.
        % Increase it to reduce the number of saved points and avoid
        % array-size errors on very long records.
        downsample = 1
    end

    properties (Access = protected)

        % Query that returns the binary waveform samples of channel %i.
        % Assigned by subclasses as the mnemonics differ between models.
        data_query_cmd = ':CHANnel%i:DATA?'
    end

    methods (Access = public)
        function this = MyRohdeScope(varargin)

            this.Trace.name_x = 'Time';
            this.Trace.name_y = 'Voltage';
            this.Trace.unit_x = 's';
            this.Trace.unit_y = 'V';
        end

        function readTrace(this)
            ch = this.channel;

            % Query the waveform header: XStart, XStop, RecordLength and
            % ValuesPerSample (comma separated).
            res = queryString(this, ...
                sprintf(':CHANnel%i:DATA:HEADer?', ch));
            hdr = sscanf(strrep(deblank(res), ',', ' '), '%g');

            x_start = hdr(1);
            x_stop  = hdr(2);

            % Read raw y data (already scaled to volts by the REAL format)
            y = readY(this, ch);
            n = length(y);
            x = linspace(x_start, x_stop, n);

            % Optionally decimate the trace. Done here rather than only in
            % the save routine so the reduced data reaches every consumer
            % (plot, DAQ, manual save). n0 mirrors MyTrace.downsample.
            ds = this.downsample;
            if ds > 1
                n0 = ceil(ds/2);
                x = x(n0:ds:end);
                y = y(n0:ds:end);
            end

            this.Trace.x = x;
            this.Trace.y = y;
            this.Trace.unit_x = 's';
            this.Trace.unit_y = 'V';

            triggerNewData(this);
        end

        % Run control. R&S scopes use root-level RUN/STOP/SINGle commands.
        function acquireContinuous(this)
            writeString(this, 'RUN');
        end

        function acquireSingle(this)
            writeString(this, 'SINGle');
        end

        function stopAcquisition(this)
            writeString(this, 'STOP');
        end
    end

    methods (Access = protected)

        % Read the binary waveform of a channel. The data format command
        % is common to both models, only the query mnemonic differs and is
        % supplied through data_query_cmd.
        function y = readY(this, ch)

            % REAL,32 returns the samples in volts, LSBFirst matches the
            % little-endian byte order used by MATLAB below.
            this.Comm.ByteOrder = 'littleEndian';

            writeStrings(this, ...
                ':FORMat:DATA REAL,32', ...
                ':FORMat:BORDer LSBFirst', ...
                sprintf(this.data_query_cmd, ch));

            y = double(binblockread(this.Comm, 'float32'));

            % Read off the terminating character that binblockread leaves
            % in the input buffer.
            if this.Comm.BytesAvailable >= 1
                fread(this.Comm, this.Comm.BytesAvailable, 'uint8');
            end
        end
    end

    methods
        function set.channel(this, val)
            assert(isnumeric(val) && isscalar(val) && val == floor(val) ...
                && val >= 1 && val <= this.channel_no, ...
                sprintf(['Channel must be an integer between 1 and ' ...
                '%i.'], this.channel_no));
            this.channel = val;
        end

        function set.downsample(this, val)
            assert(isnumeric(val) && isscalar(val) && isfinite(val), ...
                'Downsample factor must be a finite scalar.');

            % Coerce to a valid factor (integer >= 1) rather than erroring
            this.downsample = max(1, round(val));
        end
    end
end
